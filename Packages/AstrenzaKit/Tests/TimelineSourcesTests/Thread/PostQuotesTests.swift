import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing

@testable import TimelineSources

/// The posts that quote a post: which they are, how the store is read for them, and how their list grows.
@MainActor @Suite(.hangCap)
struct PostQuotesTests {
  private typealias Store = PostThreadSourceTests.SharedStore
  private static let alice = TestSigner(label: "quotes-alice")
  private static let bob = TestSigner(label: "quotes-bob")
  private static let post = alice.sign(createdAt: 100, kind: 1, content: "the post")

  private static func note(
    _ second: Int64, _ tag: NostrKit.Tag? = nil, _ text: String = "", by author: TestSigner = bob
  )
    -> Event
  {
    author.sign(createdAt: second, kind: 1, tags: [tag ?? ["q", post.id.hex]], content: "note \(second) \(text)")
  }

  /// By the tag of NIP-18 and by both ways of older clients; no answer is one, and neither the list nor the number under
  /// the post has what was deleted or muted.
  @Test func quotesAreToldFromAnswers() async throws {
    let id = Self.post.id.hex
    let link = "nostr:\(try NIP19Entity.note(Self.post.id).bech32())"
    let quotes = [
      Self.note(500), Self.note(490, ["e", id, "", "mention"]), Self.note(480, ["e", id], link),
    ]
    let answers = [Self.note(470, ["e", id, "", "root"], link), Self.note(460, ["e", id])]
    let deleted = Self.note(450)
    let deletion = Self.bob.sign(createdAt: 600, kind: 5, tags: [["e", deleted.id.hex]], content: "")
    let muted = Self.note(440, by: Self.alice)
    let store = Store([Self.post, deleted, deletion, muted] + quotes + answers)
    let rules = MuteRules(
      [MuteItem(kind: .person, value: Self.alice.publicKey.hex)], account: Self.bob.publicKey, at: 0, version: 1)
    let found = try await PostQuotesFeed(store: store, post: Self.post.id, mutes: rules).posts()
    #expect(found.page.events == quotes && found.next == nil)

    let source = PostThreadSource()
    source.take(try await PostThreadFeed(store: store).readReactions(to: Self.post.postName, mutes: rules))
    #expect(source.reactions.shown(on: Self.post.id).quotes == 3)
    #expect(source.reactions.touches([Self.note(700)]) && !source.reactions.touches(answers))
    #expect(
      source.reactions.touches([Self.bob.sign(createdAt: 700, kind: 5, tags: [["e", quotes[0].id.hex]], content: "")]))
  }

  /// A quote below hundreds of answers is found, and every quote is listed once however the pages of the two tags end.
  @Test func quotesAreFoundBelowManyAnswers() async throws {
    let id = Self.post.id.hex
    let answers = (0..<Int64(PostQuotesFeed.step * 2 + 10)).map { Self.note(5_000 - $0, ["e", id, "", "root"]) }
    let named = (0..<Int64(PostQuotesFeed.step + 10)).map { Self.note(4_990 - $0 * 3) }
    let old = Self.note(200, ["e", id, "", "mention"])
    let feed = PostQuotesFeed(store: Store(answers + named + [old]), post: Self.post.id)
    var found: [Event] = []
    var below: TimelineCursor?
    repeat {
      let page = try await feed.posts(below: below)
      found += page.page.events
      below = page.next
    } while below != nil
    #expect(found == named + [old])
  }

  /// Once the reader moved the list, what relays bring goes below the last quote, and what belongs above it waits for a
  /// pull: nothing moves the post being read.
  @Test func aListTheReaderMovedGrowsAtItsEndAlone() async throws {
    let notes = (1...5).map { Self.note($0 * 100) }
    let store = Store([notes[1], notes[3]])
    let feed = PostQuotesFeed(store: store, post: Self.post.id)
    let source = PostQuotesSource()
    source.take(try await feed.posts().page)
    #expect(source.quotes == [notes[3], notes[1]].map(\.id))
    store.add([notes[2]])
    source.take(try await feed.posts().page)
    #expect(source.quotes == [notes[3], notes[2], notes[1]].map(\.id))
    store.add([notes[0], notes[4]])
    source.take(try await feed.posts().page, growsAtEnd: true)
    #expect(source.quotes == [notes[3], notes[2], notes[1], notes[0]].map(\.id))
    source.restart(with: try await feed.posts().page)
    #expect(source.quotes == notes.reversed().map(\.id))
  }
}
