import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let me = TestSigner(label: "activity-me")
private let alice = TestSigner(label: "activity-alice")

/// The rows of reactions and reposts (docs/spec.md, "Mentions").
struct HomeActivityTests {
  private let mine = me.sign(
    createdAt: 100, kind: 1, tags: [], content: "Look https://example.com/a.jpg https://example.com/page")

  private func reaction(_ content: String, tags: [NostrKit.Tag] = []) -> Event {
    let named: [NostrKit.Tag] = [["e", mine.id.hex], ["p", me.publicKey.hex]]
    return alice.sign(createdAt: 200, kind: 7, tags: named + tags, content: content)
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

  /// The row loads the emoji's picture and nothing of the post it is about but its text's needs, and keeps its layout
  /// from the first frame on, whatever comes.
  @Test func theRowKeepsItsLayoutWhateverResolves() throws {
    var list = HomeMaterializer(authors: nil, activityAccount: me.publicKey)
    let custom = reaction(":wave:", tags: [["emoji", "wave", "https://example.com/wave.png"]])
    _ = list.start([custom], cut: false)
    func row() throws -> HomePost { try #require(list.post(custom.id)) }
    let before = try row().rowLayout { _ in true }
    let emoji = ResolveJob.image("https://example.com/wave.png", .emoji)
    #expect(
      try row().resolveJobs(ready: { _, _ in false }, loadable: { _ in true }) == [
        .profile(alice.publicKey), emoji, .note(mine.id),
      ])
    _ = list.ingest([mine])
    #expect(try row().card?.post?.text.hasPrefix("Look") == true)
    #expect(try row().rowLayout { _ in true } == before)
    #expect(
      try row().resolveJobs(ready: { _, _ in false }, loadable: { _ in true }) == [.profile(alice.publicKey), emoji])
    _ = list.ingest([me.sign(createdAt: 300, kind: 5, tags: [["e", mine.id.hex]], content: "")])
    #expect(try row().card?.note?.isDeleted == true)
    #expect(try row().rowLayout { _ in true } == before)
  }
}
