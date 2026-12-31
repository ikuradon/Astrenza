import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "card-alice")
private let bob = TestSigner(label: "card-bob")
private let stranger = TestSigner(label: "card-stranger")

private func note(_ signer: TestSigner, _ second: Int64, _ content: String = "", tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(createdAt: second, kind: 1, tags: tags, content: content.isEmpty ? "note \(second)" : content)
}

private func quote(_ signer: TestSigner, _ second: Int64, of target: Event, relay: String = "") -> Event {
  note(signer, second, "a quote", tags: [["q", target.id.hex, relay, target.pubkey.hex]])
}

private func repost(_ signer: TestSigner, _ second: Int64, of target: Event, relay: String = "") -> Event {
  signer.sign(createdAt: second, kind: 6, tags: [["e", target.id.hex, relay], ["p", target.pubkey.hex]], content: "")
}

private func deletion(_ signer: TestSigner, _ second: Int64, of id: EventID) -> Event {
  signer.sign(createdAt: second, kind: 5, tags: [["e", id.hex]], content: "")
}

private func profile(_ signer: TestSigner, _ second: Int64, name: String) -> Event {
  signer.sign(createdAt: second, kind: 0, content: "{\"name\":\"\(name)\"}")
}

private func materializer() -> HomeMaterializer {
  HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
}

private func card(_ home: HomeMaterializer, _ post: Event) -> HomeCardNote? {
  home.post(post.id)?.card
}

/// The cards of quoted and reposted notes (decision 0002, "Resolvers", by-id reads): every state draws in the card's
/// fixed height, so each change is a content-only resolve of the post.
struct HomeCardNoteTests {
  @Test func aQuoteCardWaitsForItsNoteAndShowsItOnceStored() throws {
    var home = materializer()
    let quoted = note(stranger, 100, "the quoted note")
    let post = quote(alice, 200, of: quoted)
    _ = home.start([post], cut: false)
    #expect(card(home, post)?.name == quoted.postName)
    #expect(card(home, post)?.state == .loading)
    #expect(home.waitsForCard(quoted))
    let update = home.ingest([quoted])
    #expect(update.resolved == [post.id])
    #expect(update.top.isEmpty && update.late.isEmpty && update.appended.isEmpty)
    let shown = try #require(card(home, post)?.note)
    #expect(shown.text == "the quoted note")
    #expect(shown.isSupported)
    #expect(!home.waitsForCard(quoted))
    // The stranger's note is no home post.
    #expect(home.order.count == 1)
  }

  @Test func aQuoteCardTakesItsNoteFromTheSameIngestOrTheContext() {
    let quoted = note(stranger, 100, "the quoted note")
    let post = quote(alice, 200, of: quoted)
    var together = materializer()
    _ = together.start([quoted, post], cut: false)
    #expect(card(together, post)?.note?.text == "the quoted note")
    var context = materializer()
    _ = context.start([post], context: [quoted], cut: false)
    #expect(card(context, post)?.note?.text == "the quoted note")
    #expect(context.post(quoted.id) == nil)
  }

  /// A note quoted by a home author's post and written by a home author stays a post of its own when the store
  /// inserts it: the card shows it too.
  @Test func aQuotedHomeNoteIsAPostAndFillsTheCard() {
    var home = materializer()
    let quoted = note(bob, 100, "bob's note")
    let post = quote(alice, 200, of: quoted)
    _ = home.start([post], cut: false)
    let update = home.ingest([quoted])
    #expect(update.appended == [quoted.id])
    #expect(update.resolved == [post.id])
    #expect(card(home, post)?.note?.text == "bob's note")
  }

  @Test func aCardShowsNotFoundOrFailedUntilTheNoteIsStored() {
    var home = materializer()
    let missing = note(stranger, 100, "missing")
    let failing = note(stranger, 90, "failing")
    let first = quote(alice, 200, of: missing)
    let second = repost(bob, 190, of: failing)
    _ = home.start([first, second], cut: false)
    let ended = home.notesEnded(notFound: [missing.postName], failed: [failing.postName])
    #expect(ended == [first.id, second.id])
    #expect(card(home, first)?.state == .notFound)
    #expect(card(home, second)?.state == .failed)
    // The repost's body keeps its placeholder: only a stored note fills it.
    guard case .repost(_, _, nil)? = home.post(second.id)?.body else {
      Issue.record("the repost's body changed")
      return
    }
    // The same end again changes nothing.
    #expect(home.notesEnded(notFound: [missing.postName], failed: []).isEmpty)
    // A post accepted later shows the kept end.
    let later = quote(bob, 300, of: missing)
    _ = home.ingest([later])
    #expect(card(home, later)?.state == .notFound)
    // A note stored later fills every card of it.
    let update = home.ingest([missing, failing])
    #expect(update.resolved == [later.id, first.id, second.id])
    #expect(card(home, first)?.note?.text == "missing")
    #expect(card(home, later)?.note?.text == "missing")
    #expect(card(home, second)?.note?.text == "failing")
    // An end for a stored note changes nothing.
    #expect(home.notesEnded(notFound: [missing.postName], failed: [failing.postName]).isEmpty)
    #expect(card(home, first)?.note?.text == "missing")
  }

  /// Only the stored note's author deletes it from a card, a quote's as a repost's.
  @Test func aQuoteCardShowsADeletionByTheNotesAuthorOnly() {
    var home = materializer()
    let quoted = note(stranger, 100, "the quoted note")
    let post = quote(alice, 200, of: quoted)
    _ = home.start([quoted, post], cut: false)
    #expect(home.ingest([deletion(alice, 300, of: quoted.id)]).resolved.isEmpty)
    #expect(card(home, post)?.note?.text == "the quoted note")
    let update = home.ingest([deletion(stranger, 300, of: quoted.id)])
    #expect(update.resolved == [post.id])
    #expect(update.removed.isEmpty)
    #expect(card(home, post)?.note?.isDeleted == true)
    #expect(card(home, post)?.note?.text == "")
    // A deletion stored before the note keeps its text out.
    var early = materializer()
    let other = note(stranger, 90, "deleted first")
    let second = quote(bob, 190, of: other)
    _ = early.start([deletion(stranger, 150, of: other.id), second], cut: false)
    _ = early.ingest([other])
    #expect(card(early, second)?.note?.isDeleted == true)
  }

  /// A quote card draws a kind 1's text; any other kind shows as unsupported in the same card. A repost's body takes
  /// a kind 1 only, so its card's placeholder stays as it was.
  @Test func aNoteOfAnotherKindIsUnsupportedInTheCard() {
    var home = materializer()
    let highlight = stranger.sign(createdAt: 100, kind: 9802, content: "a highlight")
    let post = quote(alice, 200, of: highlight)
    let shared = repost(bob, 190, of: highlight)
    _ = home.start([post, shared], cut: false)
    let update = home.ingest([highlight])
    #expect(update.resolved == [post.id, shared.id])
    #expect(card(home, post)?.note?.kind == 9802)
    #expect(card(home, post)?.note?.isSupported == false)
    #expect(card(home, post)?.note?.text == "")
    #expect(card(home, shared)?.note?.isSupported == false)
    guard case .repost(_, _, nil)? = home.post(shared.id)?.body else {
      Issue.record("the repost's body took another kind")
      return
    }
  }

  @Test func aCardShowsItsNotesAuthorsProfileAndAsksForItOnlyOnceItShowsTheNote() throws {
    var home = materializer()
    let quoted = note(stranger, 100, "the quoted note")
    let post = quote(alice, 200, of: quoted)
    _ = home.start([post], context: [profile(alice, 10, name: "Alice")], cut: false)
    let all = { (_: String) in true }
    let none = { (_: String, _: ImageUse) in false }
    let waiting = try #require(home.post(post.id))
    #expect(!waiting.resolveJobs(ready: none, loadable: all).contains(.profile(stranger.publicKey)))
    _ = home.ingest([quoted])
    let shown = try #require(home.post(post.id))
    #expect(shown.resolveJobs(ready: none, loadable: all).last == .profile(stranger.publicKey))
    let update = home.ingest([profile(stranger, 20, name: "Stranger")])
    #expect(update.resolved == [post.id])
    #expect(card(home, post)?.note?.profile?.name == "Stranger")
    let named = try #require(home.post(post.id))
    #expect(!named.resolveJobs(ready: none, loadable: all).contains(.profile(stranger.publicKey)))
  }

  /// Under a content warning the cover hides the quote card: nothing is asked for it, neither its note nor its author.
  @Test func aCoveredPostAsksNothingForItsQuoteCard() throws {
    var home = materializer()
    let quoted = note(stranger, 100, "the quoted note")
    let post = note(alice, 200, "covered", tags: [["q", quoted.id.hex], ["content-warning", ""]])
    _ = home.start([quoted, post], context: [profile(alice, 10, name: "Alice")], cut: false)
    let shown = try #require(home.post(post.id))
    #expect(
      !shown.resolveJobs(ready: { _, _ in false }, loadable: { _ in true }).contains(.profile(stranger.publicKey)))
    var waiting = materializer()
    _ = waiting.start([post], context: [profile(alice, 10, name: "Alice")], cut: false)
    let covered = try #require(waiting.post(post.id))
    #expect(covered.resolveJobs(ready: { _, _ in false }, loadable: { _ in true }).isEmpty)
  }

  /// A card asks for its note by id while it shows none: loading, and after a lookup that ended without it (the
  /// scheduler holds that one for its wait). The lookup's end reaches the card as a resolver result. Once stored, the
  /// note is not asked for again; a repost's card asks the same way.
  @Test func aCardAsksForItsNoteUntilItShowsIt() throws {
    var home = materializer()
    let quoted = note(stranger, 100, "the quoted note")
    let target = note(stranger, 90, "the reposted note")
    let first = quote(alice, 200, of: quoted)
    let second = repost(bob, 190, of: target)
    _ = home.start(
      [first, second], context: [profile(alice, 10, name: "Alice"), profile(bob, 10, name: "Bob")], cut: false)
    let none = { (_: String, _: ImageUse) in false }
    let all = { (_: String) in true }
    #expect(try #require(home.post(first.id)).resolveJobs(ready: none, loadable: all) == [.note(quoted.postName)])
    #expect(try #require(home.post(second.id)).resolveJobs(ready: none, loadable: all) == [.note(target.postName)])
    let changed = home.apply([.notes(notFound: [quoted.postName], failed: [target.postName])])
    #expect(changed == [first.id, second.id])
    #expect(card(home, first)?.state == .notFound && card(home, second)?.state == .failed)
    #expect(try #require(home.post(first.id)).resolveJobs(ready: none, loadable: all) == [.note(quoted.postName)])
    #expect(try #require(home.post(second.id)).resolveJobs(ready: none, loadable: all) == [.note(target.postName)])
    _ = home.ingest([quoted, target])
    #expect(try #require(home.post(first.id)).resolveJobs(ready: none, loadable: all) == [.profile(stranger.publicKey)])
    #expect(
      try #require(home.post(second.id)).resolveJobs(ready: none, loadable: all) == [.profile(stranger.publicKey)])
  }
}

/// What a post says about where its card's note may be found: untrusted hints, kept as written for the planner.
struct HomeCardHintTests {
  @Test func aQuoteTagGivesItsRelayAndAuthor() {
    let quoted = note(stranger, 100)
    let post = quote(alice, 200, of: quoted, relay: "wss://hint.example.com")
    let hints = HomePost(event: post)?.card?.hints
    #expect(hints?.explicit == ["wss://hint.example.com"])
    #expect(hints?.author == stranger.publicKey)
    #expect(hints?.referencing == [post.id])
  }

  @Test func anNeventGivesItsRelaysAndAuthorBeforeTheQuoteTags() throws {
    let quoted = note(stranger, 100)
    let pointer = EventPointer(
      id: quoted.id, relays: ["wss://one.example.com", "wss://two.example.com"], author: stranger.publicKey)
    let uri = try NostrURI.uri(for: .nevent(pointer))
    let post = note(alice, 200, "see \(uri)", tags: [["q", quoted.id.hex, "wss://three.example.com"]])
    let hints = HomePost(event: post)?.card?.hints
    #expect(HomePost(event: post)?.card?.name == quoted.postName)
    #expect(hints?.explicit == ["wss://one.example.com", "wss://two.example.com", "wss://three.example.com"])
    #expect(hints?.author == stranger.publicKey)
  }

  @Test func aRepostGivesItsETagRelayAndPTagAuthor() {
    let target = note(stranger, 100)
    let shared = repost(alice, 200, of: target, relay: "wss://hint.example.com")
    let card = HomePost(event: shared)?.card
    #expect(card?.name == target.postName)
    #expect(card?.hints.explicit == ["wss://hint.example.com"])
    #expect(card?.hints.author == stranger.publicKey)
    #expect(card?.hints.referencing == [shared.id])
    #expect(card?.state == .loading)
  }

  @Test func aPostWithoutAQuoteHasNoCard() {
    #expect(HomePost(event: note(alice, 100, "plain"))?.card == nil)
  }
}
