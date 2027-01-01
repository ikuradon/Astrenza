import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

/// The line above a reply's text: whom it answers, and one line of that post.
struct HomeAnsweredTests {
  private static let alice = TestSigner(label: "answered-alice")
  private static let bob = TestSigner(label: "answered-bob")

  private func note(_ second: Int64, _ content: String, tags: [NostrKit.Tag] = []) -> Event {
    Self.bob.sign(createdAt: second, kind: 1, tags: tags, content: content)
  }

  private func reply(_ second: Int64, to parent: Event, relay: String = "") -> Event {
    Self.alice.sign(
      createdAt: second, kind: 1, tags: [["e", parent.id.hex, relay, "reply"], ["p", parent.pubkey.hex]],
      content: "yes")
  }

  private func jobs(_ post: HomePost?) -> [ResolveJob] {
    post?.resolveJobs(ready: { _, _ in false }, loadable: { $0.hasPrefix("https://") }) ?? []
  }

  private func words(_ home: HomeMaterializer, _ row: EventID) -> [HomeTextRun]? {
    home.post(row)?.answered?.card.post?.runs
  }

  /// Everything about the post answered can come late, and nothing of it is part of what sizes the row.
  @Test func whatAReplyAnswersComesLateAndLeavesTheRowItsHeight() throws {
    let parent = note(100, "shall we\n\n  meet?")
    let row = reply(200, to: parent)
    var home = HomeMaterializer(authors: [Self.alice.publicKey])
    _ = home.start([row], cut: false)
    var layouts = [home.post(row.id)?.rowLayout { _ in true }]
    func answered() throws -> HomeAnswered { try #require(home.post(row.id)?.answered) }

    #expect(try answered().author == Self.bob.publicKey, "as its tags say")
    #expect(try answered().name == nil && answered().card.state == .loading)
    #expect(jobs(home.post(row.id)).contains(.note(parent.postName)))
    #expect(jobs(home.post(row.id)).contains(.profile(Self.bob.publicKey)))

    #expect(home.notesEnded(notFound: [parent.postName], failed: []) == [row.id])
    #expect(try answered().card.state == .notFound)
    layouts.append(home.post(row.id)?.rowLayout { _ in true })

    #expect(home.ingest([Self.bob.sign(createdAt: 10, kind: 0, content: #"{"name":"Bob"}"#)]).resolved == [row.id])
    #expect(try answered().name == "Bob")
    #expect(home.ingest([parent]).resolved == [row.id])
    #expect(words(home, row.id) == [.text("shall we meet?")])
    #expect(!jobs(home.post(row.id)).contains(.note(parent.postName)))
    layouts.append(home.post(row.id)?.rowLayout { _ in true })

    #expect(home.judged([parent.id], among: [parent.id]) { _ in nil }.changed == [row.id])
    #expect(try answered().card.state == .muted && answered().author == nil && answered().name == nil)
    #expect(words(home, row.id) == nil)
    layouts.append(home.post(row.id)?.rowLayout { _ in true })
    #expect(home.judged([], among: [parent.id]) { _ in nil }.changed == [row.id])
    #expect(try answered().name == "Bob" && words(home, row.id) == [.text("shall we meet?")])

    let deletion = Self.bob.sign(createdAt: 300, kind: 5, tags: [["e", parent.id.hex]], content: "")
    #expect(home.ingest([deletion]).resolved == [row.id])
    #expect(try answered().card.note?.isDeleted == true && words(home, row.id) == nil)
    layouts.append(home.post(row.id)?.rowLayout { _ in true })
    #expect(Set(layouts).count == 1)
  }

  /// A repost draws the reply it reposts whole, with its line; a quote card has no room for one.
  @Test func aRepostedReplySaysWhatItAnswersAndAQuotedOneDoesNot() {
    let parent = note(100, "the start")
    let target = reply(200, to: parent)
    let repost = Self.alice.sign(createdAt: 300, kind: 6, tags: [["e", target.id.hex]], content: "")
    let quote = Self.alice.sign(createdAt: 400, kind: 1, tags: [["q", target.id.hex]], content: "this")
    var home = HomeMaterializer(authors: [Self.alice.publicKey])
    _ = home.start([quote, repost], context: [target], cut: false)
    #expect(home.post(repost.id)?.repostedPost?.answered?.card.state == .loading)
    #expect(home.ingest([parent]).resolved == [repost.id])
    #expect(home.post(repost.id)?.repostedPost?.answered?.card.post?.runs == [.text("the start")])
    #expect(home.post(quote.id)?.quotedPost != nil && home.post(quote.id)?.quotedPost?.answered == nil)
  }

  /// Only what one line can show is drawn, and asked for.
  @Test func theLineIsCutAndAsksOnlyForWhatItDraws() throws {
    let far = String(repeating: "word ", count: 100)
    let emoji = [["emoji", "near", "https://example.com/near.png"], ["emoji", "far", "https://example.com/far.png"]]
    let parent = note(100, ":near: \(far) :far:", tags: emoji.map { NostrKit.Tag($0) })
    let row = reply(200, to: parent)
    var home = HomeMaterializer(authors: [Self.alice.publicKey])
    _ = home.start([row], context: [parent], cut: false)
    let line = try #require(home.post(row.id)?.answered?.card.post)
    #expect(line.text.count < 150 && line.text.hasPrefix(":near: word word"))
    let wanted = jobs(home.post(row.id))
    #expect(wanted.contains(.image("https://example.com/near.png", .emoji)))
    #expect(!wanted.contains(.image("https://example.com/far.png", .emoji)))
  }

  /// Anybody can write to the account, and would choose where the app connects.
  @Test func inMentionsTheRelayAReplyNamesIsNotAsked() {
    let row = reply(200, to: note(100, "mine"), relay: "wss://named.example.com")
    #expect(HomePost(event: row)?.answered?.card.hints.explicit == ["wss://named.example.com"])
    #expect(HomePost(event: row, showsActivity: true)?.answered?.card.hints.explicit.isEmpty == true)
  }
}
