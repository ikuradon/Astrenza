import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing

@testable import TimelineSources

/// The posts the account bookmarked and those it reacted to: which they are, in which order, and how their list grows.
@MainActor @Suite(.hangCap)
struct CollectedPostsTests {
  private typealias Store = PostThreadSourceTests.SharedStore
  private static let me = TestSigner(label: "collected-me")
  private static let alice = TestSigner(label: "collected-alice")
  private static let bob = TestSigner(label: "collected-bob")

  private static func note(_ second: Int64, by author: TestSigner = alice) -> Event {
    author.sign(createdAt: second, kind: 1, content: "note \(second)")
  }

  private static func bookmarks(_ tags: [NostrKit.Tag], _ content: String = "") -> Event {
    me.sign(createdAt: 9_000, kind: 10_003, tags: tags, content: content)
  }

  private static func reaction(to post: Event, _ second: Int64, _ content: String = "+") -> Event {
    me.sign(createdAt: second, kind: 7, tags: [["e", post.id.hex], ["p", post.pubkey.hex]], content: content)
  }

  private func feed(_ store: Store, _ collection: PostCollection, _ mutes: MuteRules = .none) -> CollectedPostsFeed {
    CollectedPostsFeed(store: store, collection: collection, account: Self.me.publicKey, mutes: mutes)
  }

  private func step(_ source: CollectedPostsSource, _ feed: CollectedPostsFeed, _ count: Int = 20) async throws {
    let (names, hidesSome) = try await feed.names()
    source.take(names, hidesSome: hidesSome)
    let next = source.next(count)
    source.take(try await feed.posts(named: next.map(\.name)), of: next)
  }

  /// The one put in last stands on top, an article in the version of now. What was deleted or muted is left out, what
  /// nobody has is counted, and that there is a private part is said.
  @Test func bookmarksStandAsTheirListHasThem() async throws {
    let notes = [Self.note(100), Self.note(200), Self.note(300, by: Self.bob), Self.note(400)]
    let article = Self.alice.sign(
      createdAt: 50, kind: 30_023, tags: [["d", "tulips"], ["title", "Tulips"]], content: "About tulips.")
    let deletion = Self.alice.sign(createdAt: 500, kind: 5, tags: [["e", notes[3].id.hex]], content: "")
    let list = Self.bookmarks(
      [
        ["e", notes[1].id.hex], ["t", "tulips"], ["a", "30023:\(Self.alice.publicKey.hex):tulips"],
        ["e", notes[2].id.hex], ["e", Self.note(1).id.hex, "wss://relay.example.com"], ["e", notes[3].id.hex],
        ["e", notes[0].id.hex], ["e", notes[1].id.hex],
      ], "sealed")
    let rules = MuteRules(
      [MuteItem(kind: .person, value: Self.bob.publicKey.hex)], account: Self.me.publicKey, at: 0, version: 1)
    let source = CollectedPostsSource(mutes: rules)
    let feed = feed(Store(notes + [article, deletion, list]), .bookmarks, rules)
    try await step(source, feed)
    #expect(source.posts == [notes[1], notes[0], article].map(\.id))
    #expect(source.notShown == 1 && source.hidesSome)
    #expect(source.post(article.id)?.article?.title == "Tulips")
    let missing = try await feed.names().posts.first { $0.name == .id(Self.note(1).id) }
    #expect(missing?.hints.explicit == ["wss://relay.example.com"])
  }

  /// By the time of the reaction, each post once. A dislike is none, nor one that was taken back.
  @Test func whatTheAccountReactedToStandsByTheReaction() async throws {
    let notes = [Self.note(100), Self.note(200), Self.note(300), Self.note(400)]
    let taken = Self.reaction(to: notes[3], 1_000)
    let own = [
      Self.reaction(to: notes[0], 900), Self.reaction(to: notes[1], 800), Self.reaction(to: notes[0], 700, "🎉"),
      Self.reaction(to: notes[2], 600, "-"), taken,
      Self.me.sign(createdAt: 1_100, kind: 5, tags: [["e", taken.id.hex]], content: ""),
      Self.alice.sign(createdAt: 1_200, kind: 7, tags: [["e", notes[2].id.hex]], content: "+"),
    ]
    let source = CollectedPostsSource()
    try await step(source, feed(Store(notes + own), .reactions))
    #expect(source.posts == [notes[0].id, notes[1].id])
    // Older ones than the relays were asked for wait: there may be others between them.
    source.take((1...4).map { .init(name: .id(notes[$0 - 1].id), time: Int64(1_000 - $0 * 100)) }, hidesSome: false)
    #expect(source.next(20, from: 700).map(\.name) == [.id(notes[2].id)])
  }

  /// Once the reader moved the list nothing goes in above what shows, until the next pull.
  @Test func nothingMovesWhatIsRead() async throws {
    let notes = (1...6).map { Self.note($0 * 100) }
    func tags(_ numbers: [Int]) -> [NostrKit.Tag] { numbers.map { ["e", notes[$0].id.hex] } }
    let store = Store([notes[0], notes[1], notes[3], Self.bookmarks(tags([0, 1, 2, 3, 4]))])
    let (source, feed) = (CollectedPostsSource(), feed(store, .bookmarks))
    try await step(source, feed, 2)
    #expect(source.posts == [notes[3].id] && source.notShown == 1)
    source.isMoved = true
    try await step(source, feed, 2)
    #expect(source.posts == [notes[3].id, notes[1].id])

    // The two nobody had come after all, and another device put one on top and took one out.
    store.add([notes[2], notes[4], notes[5]])
    store.add([Self.me.sign(createdAt: 9_001, kind: 10_003, tags: tags([0, 2, 3, 4, 5]), content: "")])
    try await step(source, feed, 2)
    #expect(source.posts == [notes[3], notes[1], notes[0]].map(\.id))
    let first = source.first(3)
    source.restart(with: try await feed.posts(named: first.map(\.name)), of: first)
    #expect(source.posts == [notes[5], notes[4], notes[3]].map(\.id) && source.notShown == 0)
  }
}
