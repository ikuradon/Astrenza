import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let me = TestSigner(label: "activity-me")
private let alice = TestSigner(label: "activity-alice")
private let bob = TestSigner(label: "activity-bob")

/// The rows of reactions and reposts (docs/spec.md, "Mentions").
struct HomeActivityTests {
  private let mine = me.sign(
    createdAt: 100, kind: 1, tags: [], content: "Look https://example.com/a.jpg https://example.com/page")

  private func reaction(
    _ content: String, tags: [NostrKit.Tag] = [], by person: TestSigner = alice, at second: Int64 = 200
  ) -> Event {
    let named: [NostrKit.Tag] = [["e", mine.id.hex], ["p", me.publicKey.hex]]
    return person.sign(createdAt: second, kind: 7, tags: named + tags, content: content)
  }

  @Test(arguments: [
    ("+", "+"), ("", "+"), ("🔥", "🔥"), ("❤️", "+"), ("1️⃣", "1️⃣"), ("👍🏽", "👍🏽"), ("👨‍👩‍👧 yes", "👨‍👩‍👧"), ("nice", "+"), ("1", "+"),
    (":wave:", "+"), ("🔥" + String(repeating: "\u{301}", count: 5_000), "+"),
  ])
  func aReactionShowsItsEmojiOrTheHeart(content: String, shown: String) {
    let post = HomePost(event: reaction(content), showsActivity: true)
    #expect(post?.activity == .reaction(content: shown, emojiURL: nil))
  }

  /// Home reads the same batches, and a reaction is no post.
  @Test func homeIgnoresReactions() {
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([], cut: false)
    #expect(home.ingest([reaction("+"), mine]).isEmpty)
  }

  /// A row loads what it draws: everybody in it, their emoji, and the post they reacted to as a quote card draws it. Its
  /// height follows that post, and whether there is one person or several.
  @Test func theRowLoadsWhatItDrawsAndSizesToIt() throws {
    var list = HomeMaterializer(authors: nil, activityAccount: me.publicKey)
    let first = reaction(":wave:", tags: [["emoji", "wave", "https://example.com/wave.png"]])
    let again = reaction("+", at: 210)
    let second = reaction("🔥", by: bob, at: 220)
    _ = list.start([first], cut: false)
    func row() throws -> HomePost { try #require(list.post(first.id)) }
    func jobs() throws -> [ResolveJob] { try row().resolveJobs(ready: { _, _ in false }, loadable: { _ in true }) }
    func layout() throws -> HomeRowLayout { try row().rowLayout { _ in true } }
    let emoji = ResolveJob.image("https://example.com/wave.png", .emoji)
    #expect(try jobs() == [.profile(alice.publicKey), emoji, .note(mine.postName)])
    #expect(try layout() == HomeRowLayout(quote: .small))

    #expect(list.ingest([again]).resolved == [first.id])
    #expect(try !layout().isSeveral, "one person with two emoji is one person")
    #expect(list.ingest([second]).resolved == [first.id])
    #expect(try row().people.map(\.author) == [bob.publicKey, alice.publicKey])
    #expect(try row().crowd?.count == 2)
    #expect(try row().signs.map(\.id) == [second.id, again.id, first.id])
    #expect(try layout() == HomeRowLayout(quote: .small, isSeveral: true))
    #expect(try jobs() == [.profile(bob.publicKey), .profile(alice.publicKey), emoji, .note(mine.postName)])

    #expect(list.ingest([mine]).resolved == [first.id])
    #expect(try row().card?.post?.text.hasPrefix("Look") == true)
    #expect(try layout().quote == .note(media: .single(aspect: HomeMediaLayout.capAspect)))
    #expect(
      try jobs().suffix(2) == [.profile(me.publicKey), .image("https://example.com/a.jpg", .media)])
    _ = list.ingest([me.sign(createdAt: 300, kind: 5, tags: [["e", mine.id.hex]], content: "")])
    #expect(try row().card?.note?.isDeleted == true)
    #expect(try layout() == HomeRowLayout(quote: .small, isSeveral: true))
  }

  /// One tap loads all of the row in mobile data mode, and everything that comes for somebody in it draws it again.
  @Test func oneTapLoadsEverybody() throws {
    var list = HomeMaterializer(authors: nil, activityAccount: me.publicKey)
    let faces = [alice, bob].enumerated().map { number, person in
      person.sign(
        createdAt: 10, kind: 0, tags: [], content: #"{"name":"P","picture":"https://example.com/\#(number).jpg"}"#)
    }
    let wave = reaction(":wave:", tags: [["emoji", "wave", "https://example.com/wave.png"]])
    _ = list.start([reaction("+", by: bob, at: 220), wave], context: faces, cut: false)
    let name = try #require(list.order.first).id
    func row() throws -> HomePost { try #require(list.post(name)) }
    let waiting: [ResolveJob] = [
      .image("https://example.com/1.jpg", .avatar), .image("https://example.com/0.jpg", .avatar),
      .image("https://example.com/wave.png", .emoji),
    ]
    #expect(try row().waitingForAvatarTap(ready: { _, _ in false }, loadable: { _ in true }) == waiting)
    for case .image(let url, let use) in waiting {
      let before = try row()
      #expect(list.apply([.image(url, use)]) == [name])
      #expect(try row() != before)
    }
  }
}
