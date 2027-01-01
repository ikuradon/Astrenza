import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "repost-target-alice")
private let bob = TestSigner(label: "repost-target-bob")
private let carol = TestSigner(label: "repost-target-carol")
private let dave = TestSigner(label: "repost-target-dave")
private let carolsAvatar = "https://example.com/carol.png"
private let page = "https://example.com/page"
private let picture = "https://media.example.com/picture.jpg"
private let pageImage = "https://example.com/page.png"

private func note(_ signer: TestSigner, _ second: Int64, _ content: String, tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(createdAt: second, kind: 1, tags: tags, content: content)
}

private func repost(_ signer: TestSigner, _ second: Int64, of target: Event, kind: Int = 6) -> Event {
  signer.sign(createdAt: second, kind: kind, tags: [["e", target.id.hex], ["p", target.pubkey.hex]], content: "")
}

private func carolsProfile(_ second: Int64 = 10) -> Event {
  carol.sign(
    createdAt: second, kind: 0,
    content: #"{"name":"Carol","picture":"\#(carolsAvatar)","nip05":"carol@example.com"}"#)
}

private func deletion(_ signer: TestSigner, _ second: Int64, of id: EventID) -> Event {
  signer.sign(createdAt: second, kind: 5, tags: [["e", id.hex]], content: "")
}

private func loadable(_: String) -> Bool { true }

private func size(_ width: Int, _ height: Int) -> PictureSize {
  guard let size = PictureSize(width: width, height: height) else { preconditionFailure("\(width) x \(height)") }
  return size
}

/// A repost draws its stored kind 1 target as a full post (decision 0002, "Reposts"): every rule that reaches a post
/// reaches the post a repost draws, keyed by what it shows, and the repost reports the change. Its layout
/// (`HomeRowLayout.repost`) is the placeholder until the target is stored and after its author deleted it, else the
/// target's own layout.
struct HomeRepostTargetTests {
  /// The target with a picture without `dim`, a link and a quote of a stored note.
  static func richTarget(quoting quoted: Event) -> Event {
    note(carol, 100, "carol's note \(picture) \(page)", tags: [["q", quoted.id.hex]])
  }

  @Test func aStoredTargetIsDrawnAsAFullPostWithItsOwnParts() throws {
    let quoted = note(dave, 50, "dave's note")
    let target = Self.richTarget(quoting: quoted)
    let shared = repost(alice, 200, of: target)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([shared], context: [carolsProfile(), quoted, target], cut: false)
    let shown = try #require(home.post(shared.id)?.repostedPost)
    #expect(shown.id == target.id && shown.author == carol.publicKey)
    #expect(shown.profile?.name == "Carol")
    #expect(shown.link == page)
    #expect(shown.body == .media([HomeMedia(url: picture, isVideo: false)]))
    #expect(shown.card?.note?.text == "dave's note")
    let layout = try #require(home.post(shared.id)?.rowLayout(loadable: loadable))
    #expect(layout.repost == .post(shown.rowLayout(loadable: loadable)))
    #expect(layout.link == nil && layout.media == nil)
    // The target is context, no row of its own.
    #expect(home.order.count == 1)
  }

  @Test func everyStateWithoutAStoredKind1DrawsThePlaceholder() {
    let missing = note(carol, 100, "missing")
    let deleted = note(carol, 90, "deleted")
    let inner = repost(bob, 80, of: note(dave, 70, "inner"))
    let reposts = [missing, deleted, inner].enumerated().map { repost(alice, 200 + Int64($0.offset), of: $0.element) }
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start(reposts, context: [deletion(carol, 95, of: deleted.id), deleted, inner], cut: false)
    _ = home.notesEnded(notFound: [], failed: [missing.postName])
    for shared in reposts {
      #expect(home.post(shared.id)?.rowLayout(loadable: loadable).repost == .placeholder, "\(shared.id)")
      #expect(home.post(shared.id)?.repostedPost == nil)
    }
    // A repost of a repost shows the kind it reposts as unsupported.
    #expect(home.post(reposts[2].id)?.card?.note?.kind == 6)
  }

  @Test func aTargetUnderAContentWarningIsAPostWithoutLinkOrMediaParts() throws {
    let covered = note(carol, 100, "covered \(picture) \(page)", tags: [["content-warning", "spoiler"]])
    let shared = repost(alice, 200, of: covered)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([shared, covered], cut: false)
    let layout = try #require(home.post(shared.id)?.rowLayout(loadable: loadable))
    #expect(layout.repost == .post(HomeRowLayout(isCovered: true)))
    #expect(home.post(shared.id)?.repostedPost?.contentWarning == "spoiler")
  }

  @Test func theTargetArrivingChangesTheLayoutOnce() throws {
    let target = note(carol, 100, "carol's note")
    let shared = repost(alice, 200, of: target)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([shared], cut: false)
    #expect(home.post(shared.id)?.rowLayout(loadable: loadable).repost == .placeholder)
    // Not found, then failed: the placeholder in both.
    #expect(home.notesEnded(notFound: [target.postName], failed: []) == [shared.id])
    #expect(home.post(shared.id)?.rowLayout(loadable: loadable).repost == .placeholder)
    let update = home.ingest([target])
    #expect(update.resolved == [shared.id])
    #expect(home.post(shared.id)?.rowLayout(loadable: loadable).repost == .post(HomeRowLayout()))
  }

  @Test func aDeletionAfterTheTargetShowedDrawsThePlaceholder() {
    let target = note(carol, 100, "carol's note")
    let shared = repost(alice, 200, of: target)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([shared, target], cut: false)
    #expect(home.post(shared.id)?.repostedPost != nil)
    let update = home.ingest([deletion(carol, 300, of: target.id)])
    #expect(update.resolved == [shared.id])
    #expect(home.post(shared.id)?.repostedPost == nil)
    #expect(home.post(shared.id)?.card?.note?.isDeleted == true)
    #expect(home.post(shared.id)?.rowLayout(loadable: loadable).repost == .placeholder)
  }

  /// Each resolver result reaches the post the repost draws, and the repost reports it once; a page and a picture's
  /// size change its layout.
  @Test func everyResultReachesTheDrawnTarget() throws {
    let quoted = note(dave, 50, "dave's note")
    let target = Self.richTarget(quoting: quoted)
    let shared = repost(alice, 200, of: target)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([shared], context: [carolsProfile(), quoted, target], cut: false)
    func shown() throws -> HomePost { try #require(home.post(shared.id)?.repostedPost) }
    func layout() -> HomeRepostLayout? { home.post(shared.id)?.rowLayout(loadable: loadable).repost }
    let address = try #require(try shown().profile?.nip05)
    #expect(home.apply([.nip05(carol.publicKey, address, .verified)]) == [shared.id])
    #expect(try shown().resolved.nip05 == .verified)
    #expect(home.apply([.image(carolsAvatar, .avatar)]) == [shared.id])
    #expect(try shown().resolved.picturesReady == 1)
    let before = layout()
    #expect(home.apply([.preview(page, LinkPreview(title: "A page", image: pageImage))]) == [shared.id])
    #expect(try shown().resolved.linkPreview?.title == "A page")
    #expect(layout() != before)
    let read = layout()
    #expect(home.apply([.pictureSize(picture, size(400, 1_200))]) == [shared.id])
    #expect(try shown().resolved.mediaSize == size(400, 1_200))
    #expect(layout() != read)
    // A newer profile of the target's author reaches it too.
    let renamed = carol.sign(createdAt: 20, kind: 0, content: #"{"name":"Carol 2"}"#)
    #expect(home.ingest([renamed]).resolved == [shared.id])
    #expect(try shown().profile?.name == "Carol 2")
  }

  /// A target filled after a page or a picture's size was learned is drawn with them from its first frame.
  @Test func aTargetFilledLaterTakesTheResultsKnownForIt() throws {
    let target = note(carol, 100, "carol's note \(picture) \(page)")
    let shared = repost(alice, 200, of: target)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([shared], cut: false)
    _ = home.apply([
      .preview(page, LinkPreview(title: "A page", image: nil)),
      .pictureSize(picture, size(300, 100)),
    ])
    _ = home.ingest([target])
    let shown = try #require(home.post(shared.id)?.repostedPost)
    #expect(shown.resolved.linkRead && shown.resolved.linkPreview?.title == "A page")
    #expect(shown.resolved.mediaSize == size(300, 100))
  }

  @Test func twoRepostsOfOneNoteAreBothReported() {
    let target = note(carol, 100, "carol's note \(page)")
    let first = repost(alice, 200, of: target)
    let second = repost(bob, 190, of: target)
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    _ = home.start([first, second], cut: false)
    #expect(home.ingest([target]).resolved == [first.id, second.id])
    #expect(home.apply([.preview(page, nil)]) == [first.id, second.id])
  }

  /// The target's quote card waits under the repost: its lookup's end and its note reach it.
  @Test func theTargetsQuoteCardIsFilledOneLevelDown() throws {
    let quoted = note(dave, 50, "dave's note")
    let target = note(carol, 100, "quoting", tags: [["q", quoted.id.hex]])
    let shared = repost(alice, 200, of: target)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([shared, target], cut: false)
    #expect(home.post(shared.id)?.repostedPost?.card?.state == .loading)
    #expect(home.waitsForCard(quoted))
    #expect(home.notesEnded(notFound: [quoted.postName], failed: []) == [shared.id])
    #expect(home.post(shared.id)?.repostedPost?.card?.state == .notFound)
    #expect(home.ingest([quoted]).resolved == [shared.id])
    #expect(home.post(shared.id)?.repostedPost?.card?.note?.text == "dave's note")
    // Its author's deletion reaches the quote card one level down.
    #expect(home.ingest([deletion(dave, 300, of: quoted.id)]).resolved == [shared.id])
    #expect(home.post(shared.id)?.repostedPost?.card?.note?.isDeleted == true)
  }

  /// A repost's jobs: its strip's (the reposter's profile, avatar and name emoji; no badge), then the jobs of the post
  /// it draws, or while it draws none its target's lookup. The author a tag names is never asked for.
  @Test func aRepostAsksForItsStripThenItsTarget() throws {
    let target = note(carol, 100, "carol's note \(page)")
    let shared = repost(alice, 200, of: target)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([shared], cut: false)
    let ready: (String, ImageUse) -> Bool = { _, _ in false }
    let placeholder = try #require(home.post(shared.id)).resolveJobs(ready: ready, loadable: loadable)
    #expect(placeholder == [.profile(alice.publicKey), .note(target.postName)])
    let alicesProfile = alice.sign(
      createdAt: 5, kind: 0, content: #"{"name":"Alice","picture":"https://example.com/a.png","nip05":"a@example.com"}"#
    )
    _ = home.ingest([alicesProfile, carolsProfile(), target])
    let jobs = try #require(home.post(shared.id)).resolveJobs(ready: ready, loadable: loadable)
    let address = try #require(home.post(shared.id)?.repostedPost?.profile?.nip05)
    #expect(
      jobs == [
        .image("https://example.com/a.png", .avatar), .nip05(carol.publicKey, address: address),
        .image(carolsAvatar, .avatar), .preview(page),
      ])
  }
}
