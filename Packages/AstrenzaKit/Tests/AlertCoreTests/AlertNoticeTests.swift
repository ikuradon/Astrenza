import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing

@testable import AlertCore

private let me = TestSigner(label: "alerts-me")
private let alice = TestSigner(label: "alerts-alice")
private let bob = TestSigner(label: "alerts-bob")

/// What an event is to the account, and how many notifications many of them are (docs/spec.md, "Notifications").
struct AlertNoticeTests {
  private static let mine = me.sign(createdAt: 100, kind: 1, content: "my post")
  private static let theirs = bob.sign(createdAt: 110, kind: 1, content: "their post")

  private static func note(_ second: Int64, _ content: String = "hello", tags: [NostrKit.Tag] = []) -> Event {
    alice.sign(createdAt: second, kind: 1, tags: tags + [["p", me.publicKey.hex]], content: content)
  }

  private static func reaction(_ second: Int64, by author: TestSigner, to post: Event = mine, _ sign: String) -> Event {
    author.sign(
      createdAt: second, kind: 7, tags: [["e", post.id.hex], ["p", me.publicKey.hex]], content: sign)
  }

  private func alerts(_ events: [Event], posts: [Event] = [mine, theirs]) -> [Alert] {
    let names = [alice.publicKey: "Alice", bob.publicKey: "Bob"]
    return events.compactMap(AlertReader(account: me.publicKey, posts: posts, names: names).alert(for:))
  }

  @Test func theStoreSaysWhosePostWasAnswered() throws {
    func tag(_ name: String, _ post: Event, _ rest: String...) -> NostrKit.Tag {
      NostrKit.Tag([name, post.id.hex] + rest)
    }
    let answer = Self.note(1, tags: [tag("e", Self.mine, "", "root")])
    let elsewhere = Self.note(2, tags: [tag("e", Self.theirs, "", "root", me.publicKey.hex)])
    let quote = Self.note(3, tags: [tag("q", Self.mine, "", me.publicKey.hex)])
    let greeting = Self.note(4)
    let reaction = Self.reaction(5, by: bob, "🔥")
    let found = alerts([answer, elsewhere, quote, greeting, reaction])
    #expect(found.map(\.kind) == [.reply, .mention, .quote, .mention, .reaction])
    #expect(found.map(\.post) == [answer.id, elsewhere.id, quote.id, greeting.id, Self.mine.id])
    #expect(found.last?.text == .text("my post") && found.last?.name == "Bob" && found.last?.isForOwnPost == true)
    #expect(found.allSatisfy { $0.otherwise == nil })
    #expect(AlertReader.postsNamed(by: [answer, quote, reaction]) == [.id(Self.mine.id)])
    // Not stored yet: the tags are all there is, and anybody can write those.
    let unknown = alerts([answer, elsewhere, quote], posts: [])
    #expect(unknown.map(\.kind) == [.mention, .reply, .quote])
    #expect(unknown.map(\.otherwise) == [nil, .mention, .mention])
  }

  /// The address of an article names the account, whether there is such an article or not.
  @Test func anArticleThatIsNotStoredMayNotExist() throws {
    let article = me.sign(createdAt: 90, kind: PostKinds.article, tags: [["d", "harbour"]], content: "An article")
    let address = try #require(article.articleAddress)
    let quote = Self.note(3, tags: [["q", address.description]])
    #expect(AlertReader.postsNamed(by: [quote]) == [.address(address)])
    let (known, unknown) = (alerts([quote], posts: [article]), alerts([quote], posts: []))
    #expect((known + unknown).map(\.kind) == [.quote, .quote])
    #expect((known + unknown).map(\.otherwise) == [nil, .mention])
  }

  @Test(arguments: [(1, [1]), (4, [1, 1, 1, 1]), (9, [5, 1, 1, 1, 1])])
  func manyAreFourAndANumber(count: Int, expected: [Int]) {
    let notices = AlertNotice.notices(of: alerts((1...count).map { Self.note(Int64($0)) }))
    #expect(notices.map(\.alerts.count) == expected)
    #expect(notices.map(\.isRest) == expected.map { $0 > 1 })
    #expect(notices.last?.newest.at == Int64(count), "iOS lists the last one it gets first")
  }

  /// However many there are, beside however many others, and nobody's name is in what goes to iOS.
  @Test func messagesAreOneThatSaysNothing() throws {
    let messages = (1...3).map {
      Alert(messageIn: Self.note(Int64($0)).id, to: me.publicKey, seenAt: 500)
    }
    let notices = AlertNotice.notices(of: alerts((1...6).map { Self.note(Int64($0)) }) + messages)
    #expect(notices.map(\.alerts.count) == [2, 1, 1, 1, 1, 3])
    let last = try #require(notices.last)
    #expect(last.newest.kind == .message && !last.isRest && !last.isPassive)
    #expect(last.alerts.allSatisfy { $0.name.isEmpty && $0.text == nil && $0.post == nil && $0.person == me.publicKey })
  }

  /// A reply beside them stays by itself, and so does every zap.
  @Test func reactionsToOnePostAreOne() throws {
    let another = me.sign(createdAt: 120, kind: 1, content: "another post")
    let events = [
      Self.reaction(1, by: bob, "+"), Self.reaction(2, by: alice, "🔥"), Self.reaction(3, by: bob, to: another, "+"),
      Self.note(4),
    ]
    let notices = AlertNotice.notices(of: alerts(events, posts: [Self.mine, another]))
    #expect(notices.map(\.alerts.count) == [2, 1, 1])
    let first = try #require(notices.first)
    #expect(first.newest.name == "Alice" && first.others == 1 && first.isPassive && !first.isRest)
    #expect(first.emoji == [ReactionEmoji(reaction: events[1]), ReactionEmoji(reaction: events[0])].compactMap(\.self))
    #expect(notices.last?.isPassive == false)
  }
}
