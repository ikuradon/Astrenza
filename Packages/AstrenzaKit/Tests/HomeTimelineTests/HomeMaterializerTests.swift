import NostrKit
import NostrTestSupport
import RelayCore
import SyncCore
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "home-alice")
private let bob = TestSigner(label: "home-bob")
private let stranger = TestSigner(label: "home-stranger")

private func note(_ signer: TestSigner, _ second: Int64, _ content: String = "", tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(createdAt: second, kind: 1, tags: tags, content: content.isEmpty ? "note \(second)" : content)
}

private func deletion(_ signer: TestSigner, _ second: Int64, of ids: [EventID]) -> Event {
  signer.sign(createdAt: second, kind: 5, tags: ids.map { ["e", $0.hex] }, content: "")
}

private func profile(_ signer: TestSigner, _ second: Int64, name: String) -> Event {
  signer.sign(createdAt: second, kind: 0, content: "{\"name\":\"\(name)\"}")
}

private func repost(_ signer: TestSigner, _ second: Int64, of target: Event, embedded: String = "") -> Event {
  signer.sign(
    createdAt: second, kind: 6, tags: [["e", target.id.hex], ["p", target.pubkey.hex]], content: embedded)
}

private func materializer(rowCap: Int = 500) -> HomeMaterializer {
  HomeMaterializer(authors: [alice.publicKey, bob.publicKey], rowCap: rowCap)
}

struct HomeMaterializerTests {
  @Test func theFirstPageIsNewestFirstWithTiesById() {
    var home = materializer()
    let tied = [note(alice, 200, "a"), note(bob, 200, "b"), note(alice, 200, "c")]
    let events = [note(alice, 100), note(bob, 300)] + tied + [note(stranger, 250), deletion(bob, 400, of: [])]
    let rows = home.start(events, cut: false)
    let expected = [events[1].id] + tied.map(\.id).sorted() + [events[0].id]
    #expect(rows == expected.map(HomeRow.post))
  }

  @Test func aCutPageEndsWithAGapRowAndLeavesOlderPostsOut() {
    var home = materializer()
    let rows = home.start([note(alice, 200), note(bob, 300)], cut: true)
    #expect(rows.last == .gap)
    #expect(home.closed)
    let update = home.ingest([note(alice, 100)])
    #expect(update.isEmpty)
  }

  @Test func newPostsAreTopLateOrAppendedByWhereTheyLand() {
    var home = materializer()
    _ = home.start([note(alice, 200), note(bob, 300)], cut: false)
    let top = note(bob, 400)
    let late = note(alice, 250)
    let older = note(bob, 100)
    let update = home.ingest([older, late, top, note(stranger, 500)])
    #expect(update.top == [top.id])
    #expect(update.late == [late.id])
    #expect(update.appended == [older.id])
    #expect(home.order.map(\.createdAt) == [400, 300, 250, 200, 100])
  }

  @Test func aBatchIsClassifiedAgainstWhatWasAcceptedBeforeIt() {
    var home = materializer()
    _ = home.start([note(alice, 200), note(alice, 100)], cut: false)
    let newer = [note(bob, 400), note(alice, 300)]
    let older = [note(bob, 50), note(alice, 80)]
    let update = home.ingest(newer + older + [note(bob, 150)])
    #expect(update.top == newer.map(\.id))
    #expect(update.late.count == 1)
    #expect(update.appended == [older[1].id, older[0].id])
  }

  /// A removed post's row stays on screen while its removal waits (R11), so a deletion never moves the bounds: a post
  /// landing between the removed newest (or oldest) post and its neighbour is a late insert, not a top insert or an
  /// append that would move shown rows at once (also during a momentum).
  @Test func aDeletionOfTheNewestOrOldestPostKeepsTheBounds() {
    var home = materializer()
    let page = [note(alice, 400), note(alice, 300), note(alice, 200), note(alice, 100)]
    _ = home.start(page, cut: false)
    _ = home.ingest([deletion(alice, 500, of: [page[0].id, page[3].id])])
    let belowRemovedNewest = note(bob, 350)
    let aboveRemovedOldest = note(bob, 150)
    let update = home.ingest([belowRemovedNewest, aboveRemovedOldest])
    #expect(update.top.isEmpty)
    #expect(update.appended.isEmpty)
    #expect(update.late == [belowRemovedNewest.id, aboveRemovedOldest.id])
    // Beyond the removed posts, a post is still a top insert or an append.
    let newer = note(bob, 450)
    let older = note(bob, 50)
    let outside = home.ingest([newer, older])
    #expect(outside.top == [newer.id])
    #expect(outside.appended == [older.id])
  }

  /// With the window closed, a post between the removed oldest post and the one above it is a late insert, not left
  /// out.
  @Test func aClosedWindowKeepsAPostAboveTheRemovedOldestPost() {
    var home = materializer()
    let page = [note(alice, 300), note(alice, 200), note(alice, 100)]
    _ = home.start(page, cut: true)
    _ = home.ingest([deletion(alice, 500, of: [page[2].id])])
    let between = note(bob, 150)
    #expect(home.ingest([between]).late == [between.id])
  }

  @Test func anEmptyTimelineAppendsWhatArrives() {
    var home = materializer()
    #expect(home.start([], cut: false).isEmpty)
    let first = note(alice, 200)
    let second = note(bob, 100)
    #expect(home.ingest([first, second]).appended == [first.id, second.id])
  }

  @Test func theRowCapClosesTheWindowWithAGapRow() {
    var home = materializer(rowCap: 2)
    _ = home.start([note(alice, 300), note(alice, 200)], cut: false)
    let update = home.ingest([note(alice, 100), note(bob, 50)])
    #expect(update.appended.isEmpty)
    #expect(update.appendsGap)
    #expect(home.ingest([note(alice, 10)]).isEmpty)
    // Newer posts still come in above.
    #expect(home.ingest([note(bob, 400)]).top.count == 1)
  }

  @Test func onlyTheAuthorsDeletionRemovesAPost() {
    var home = materializer()
    let post = note(alice, 200)
    _ = home.start([post, note(bob, 100)], cut: false)
    #expect(home.ingest([deletion(bob, 300, of: [post.id])]).removed.isEmpty)
    #expect(home.post(post.id) != nil)
    let update = home.ingest([deletion(alice, 300, of: [post.id])])
    #expect(update.removed == [post.id])
    #expect(home.post(post.id) == nil)
    #expect(home.order.count == 1)
    // A second deletion of the same post changes nothing.
    #expect(home.ingest([deletion(alice, 301, of: [post.id])]).isEmpty)
  }

  /// The home sync fetches deletions with the notes (decision 0002, M2b-6b): the home pager's filter carries kind 5
  /// in the notes piece, and a kind 5 it brings by a home author removes its target.
  @Test func homeDeletionsComeWithTheNotesAndRemoveTheirTarget() throws {
    let filter = Filter(authors: [alice.publicKey], kinds: SyncConfig().kinds, since: 0)
    let pieces = RequestPlanner.split(filter, classes: RequestPlanner.homeKindClasses)
    let notes = try #require(pieces.first { $0.kinds?.contains(1) == true })
    #expect(notes.kinds?.contains(5) == true)
    #expect(pieces.count == 1)
    var home = materializer()
    let post = note(alice, 100)
    _ = home.start([post], cut: false)
    let request = deletion(alice, 200, of: [post.id])
    #expect(notes.matches(request))
    #expect(home.ingest([request]).removed == [post.id])
  }

  @Test func aDeletionStoredBeforeItsPostKeepsThePostOut() {
    var home = materializer()
    let post = note(alice, 200)
    let events = [deletion(alice, 300, of: [post.id]), deletion(bob, 300, of: [note(bob, 150).id]), post]
    #expect(home.start(events, cut: false).isEmpty)
    let later = note(bob, 150)
    // Bob's deletion named his own post: it stays out when it arrives later.
    #expect(home.ingest([later]).isEmpty)
    #expect(home.isRemoved(later.id))
  }

  /// A deletion by someone else than the post's author, stored before the post, keeps nothing out.
  @Test func aForeignDeletionStoredBeforeAPostChangesNothing() {
    var home = materializer()
    let post = note(alice, 200)
    _ = home.start([deletion(bob, 150, of: [post.id])], cut: false)
    #expect(home.ingest([post]).appended == [post.id])
    #expect(home.post(post.id) != nil)
    #expect(!home.isRemoved(post.id))
  }

  @Test func aDeletionInTheSameIngestAsItsPostKeepsItOut() {
    var home = materializer()
    _ = home.start([note(alice, 100)], cut: false)
    let post = note(alice, 200)
    let update = home.ingest([post, deletion(alice, 300, of: [post.id])])
    #expect(update.top.isEmpty && update.removed.isEmpty)
  }

  @Test func aNewerProfileResolvesItsAuthorsPostsAndAnOlderOneDoesNot() {
    var home = materializer()
    let first = note(alice, 200)
    let other = note(bob, 100)
    _ = home.start([first, other, profile(alice, 50, name: "Alice")], cut: false)
    #expect(home.post(first.id)?.profile?.name == "Alice")
    #expect(home.post(other.id)?.profile == nil)
    let update = home.ingest([profile(alice, 60, name: "Alice 2")])
    #expect(update.resolved == [first.id])
    #expect(home.post(first.id)?.profile?.name == "Alice 2")
    #expect(home.ingest([profile(alice, 55, name: "Old")]).isEmpty)
    #expect(home.post(first.id)?.profile?.name == "Alice 2")
    // A post arriving later carries the known profile.
    let next = note(alice, 300)
    _ = home.ingest([next])
    #expect(home.post(next.id)?.profile?.name == "Alice 2")
  }

  @Test func aRepostShowsItsStoredTargetNeverTheEmbeddedEvent() {
    var home = materializer()
    let target = note(stranger, 100, "the stored note")
    let forged = stranger.sign(createdAt: 100, kind: 1, content: "forged text")
    let shared = repost(bob, 200, of: target, embedded: String(bytes: forged.rawJSON, encoding: .utf8) ?? "")
    _ = home.start([shared], cut: false)
    guard case .repost(let id, _, let shown)? = home.post(shared.id)?.body else {
      Issue.record("not a repost")
      return
    }
    #expect(id == target.id)
    #expect(shown == nil)
    let update = home.ingest([target, profile(stranger, 10, name: "Stranger")])
    #expect(update.resolved == [shared.id])
    guard case .repost(_, _, let resolved?)? = home.post(shared.id)?.body else {
      Issue.record("target not shown")
      return
    }
    #expect(resolved.text == "the stored note")
    #expect(resolved.profile?.name == "Stranger")
    // The stranger's own note is not a home post.
    #expect(home.order.count == 1)
  }

  @Test func aRepostWithItsTargetInTheSameIngestShowsIt() {
    var home = materializer()
    let target = note(stranger, 100, "target")
    let shared = repost(alice, 200, of: target)
    _ = home.start([target, shared], cut: false)
    guard case .repost(_, _, let shown?)? = home.post(shared.id)?.body else {
      Issue.record("target not shown")
      return
    }
    #expect(shown.text == "target")
  }

  /// Scenario E: a note its author deleted never stays readable inside a repost card, whether the deletion comes
  /// after the card shows it, before the note is stored, or before a new repost of it. The card keeps its size (a
  /// content-only resolve). A deletion by anyone else changes nothing.
  @Test func aDeletedNoteIsNotReadableInARepostCard() {
    var home = materializer()
    let target = note(stranger, 100, "the stored note")
    let shared = repost(alice, 200, of: target)
    _ = home.start([target, shared], cut: false)
    #expect(home.ingest([deletion(alice, 300, of: [target.id])]).resolved.isEmpty)
    #expect(card(home, shared)?.text == "the stored note")
    let update = home.ingest([deletion(stranger, 300, of: [target.id])])
    #expect(update.resolved == [shared.id])
    #expect(update.removed.isEmpty)
    #expect(card(home, shared)?.isDeleted == true)
    #expect(card(home, shared)?.text == "")
    // A new repost of the deleted note shows it deleted.
    let again = repost(bob, 400, of: target)
    _ = home.ingest([again])
    #expect(card(home, again)?.isDeleted == true)
  }

  @Test func aDeletionStoredBeforeTheRepostedNoteKeepsItsTextOut() {
    var home = materializer()
    let target = note(stranger, 100, "the stored note")
    let shared = repost(alice, 200, of: target)
    _ = home.start([deletion(stranger, 150, of: [target.id]), shared], cut: false)
    #expect(card(home, shared) == nil)
    _ = home.ingest([target])
    #expect(card(home, shared)?.isDeleted == true)
    #expect(card(home, shared)?.text == "")
    // Also when the note, the deletion and the repost come together (a cold start).
    var cold = materializer()
    _ = cold.start([target, deletion(stranger, 150, of: [target.id]), shared], cut: false)
    #expect(card(cold, shared)?.isDeleted == true)
  }

  /// A repost card of a note with a content warning carries the warning, as the note's own row does.
  @Test func aRepostCardKeepsTheNotesContentWarning() {
    var home = materializer()
    let covered = note(stranger, 100, "covered text", tags: [["content-warning", "spoiler"]])
    let bare = note(stranger, 90, "covered text", tags: [["content-warning"]])
    let shared = [repost(alice, 200, of: covered), repost(bob, 190, of: bare)]
    _ = home.start([covered, bare] + shared, cut: false)
    #expect(card(home, shared[0])?.contentWarning == "spoiler")
    #expect(card(home, shared[1])?.contentWarning == "")
  }

  private func card(_ home: HomeMaterializer, _ repost: Event) -> HomeRepostedNote? {
    guard case .repost(_, _, let note)? = home.post(repost.id)?.body else { return nil }
    return note
  }
}

/// Context (the stored deletions, profiles and repost targets read for a page or a batch) is never a post (review N1):
/// a repost's target by a followed author can be far older than the window.
struct HomeMaterializerContextTests {
  /// Scenario 1: a cut first page holds Alice's repost of Bob's old note (Bob is followed). The note comes as context:
  /// it shows in the card and is no row of its own above the gap row.
  @Test func aRepostTargetInTheContextOfACutPageIsNoRow() {
    var home = materializer()
    let old = note(bob, 10, "old note")
    let page = [note(alice, 1_001), note(alice, 1_000), repost(alice, 900, of: old)]
    let rows = home.start(page, context: [old], cut: true)
    #expect(rows == page.map { HomeRow.post($0.id) } + [.gap])
    #expect(home.post(old.id) == nil)
    #expect(card(home, page[2])?.text == "old note")
    // The window stays closed below the page: a post between the page and the old note is left out.
    #expect(home.ingest([note(bob, 500)]).isEmpty)
  }

  /// Scenario 2: rows 300 and 200, then Alice reposts Bob's old note, which the store already held (context). The
  /// older bound stays at 200, so the older page that comes next is appended, not held back as late inserts.
  @Test func aRepostTargetInTheContextOfABatchKeepsTheOlderBound() {
    var home = materializer()
    _ = home.start([note(alice, 300), note(bob, 200)], cut: false)
    let old = note(bob, 10, "old note")
    let shared = repost(alice, 400, of: old)
    let update = home.ingest([shared], context: [old])
    #expect(update.top == [shared.id])
    #expect(update.late.isEmpty && update.appended.isEmpty)
    #expect(card(home, shared)?.text == "old note")
    #expect(home.order.map(\.createdAt) == [400, 300, 200])
    let older = [note(alice, 150), note(bob, 100)]
    let next = home.ingest(older)
    #expect(next.appended == older.map(\.id))
    #expect(next.late.isEmpty)
  }

  /// Context deletions and profiles apply as in a batch; a context note nobody reposts is ignored.
  @Test func contextAppliesDeletionsAndProfilesButNeverPosts() {
    var home = materializer()
    let shown = note(alice, 300)
    _ = home.start([shown], cut: false)
    let unrelated = note(bob, 250)
    let update = home.ingest(
      [], context: [deletion(alice, 400, of: [shown.id]), profile(alice, 5, name: "Alice"), unrelated])
    #expect(update.removed == [shown.id])
    #expect(home.profile(alice.publicKey)?.name == "Alice")
    #expect(home.post(unrelated.id) == nil)
    #expect(home.order.isEmpty)
  }

  private func card(_ home: HomeMaterializer, _ repost: Event) -> HomeRepostedNote? {
    guard case .repost(_, _, let note)? = home.post(repost.id)?.body else { return nil }
    return note
  }
}

struct HomePostTests {
  @Test func mediaBoxesComeFromImetaDimElseAFixedAspect() throws {
    let event = alice.sign(
      createdAt: 1, kind: 1,
      tags: [["imeta", "url https://media.example.com/a.jpg", "dim 1200x800", "m image/jpeg"]],
      content: "look https://media.example.com/a.jpg\nand https://media.example.com/b.mp4 https://example.com/page")
    let post = try #require(HomePost(event: event))
    #expect(post.text == "look\nand https://example.com/page")
    #expect(post.link == "https://example.com/page")
    #expect(
      post.body
        == .media([
          HomeMedia(url: "https://media.example.com/a.jpg", isVideo: false, width: 1200, height: 800),
          HomeMedia(url: "https://media.example.com/b.mp4", isVideo: true),
        ]))
  }

  @Test func anImetaWithoutAURLInTheTextStillGetsABox() throws {
    let event = alice.sign(
      createdAt: 1, kind: 1, tags: [["imeta", "url https://media.example.com/c", "m video/mp4"]], content: "clip")
    let post = try #require(HomePost(event: event))
    #expect(post.body == .media([HomeMedia(url: "https://media.example.com/c", isVideo: true)]))
  }

  @Test func quotesComeFromTheQTagElseTheFirstNoteReference() throws {
    let quoted = note(bob, 1)
    let tagged = alice.sign(createdAt: 2, kind: 1, tags: [["q", quoted.id.hex]], content: "quoting")
    #expect(HomePost(event: tagged)?.quote == quoted.id)
    let uri = try NostrURI.uri(for: .note(quoted.id))
    let inline = alice.sign(createdAt: 2, kind: 1, content: "see \(uri)")
    #expect(HomePost(event: inline)?.quote == quoted.id)
    #expect(HomePost(event: note(alice, 3))?.quote == nil)
  }

  @Test func aContentWarningKeepsItsReason() {
    let covered = alice.sign(createdAt: 1, kind: 1, tags: [["content-warning", "spoiler"]], content: "x")
    #expect(HomePost(event: covered)?.contentWarning == "spoiler")
    let bare = alice.sign(createdAt: 1, kind: 1, tags: [["content-warning"]], content: "x")
    #expect(HomePost(event: bare)?.contentWarning == "")
    #expect(HomePost(event: note(alice, 1))?.contentWarning == nil)
  }

  @Test func otherKindsAreNotPosts() {
    #expect(HomePost(event: profile(alice, 1, name: "A")) == nil)
    #expect(HomePost(event: deletion(alice, 1, of: [])) == nil)
  }
}
