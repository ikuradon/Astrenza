import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import SyncCore
import Testing

@testable import TimelineSources

/// A search that stays in one list (docs/spec.md, "Search and hashtags"): what somebody wrote, or what a timeline shows.
@MainActor @Suite(.hangCap)
struct SearchScopeTests {
  typealias Store = PostThreadSourceTests.SharedStore
  nonisolated static let me = TestSigner(label: "scope-me")
  nonisolated static let alice = TestSigner(label: "scope-alice")
  nonisolated static let bob = TestSigner(label: "scope-bob")
  nonisolated static let carol = TestSigner(label: "scope-carol")

  static func note(_ second: Int64, _ text: String, by author: TestSigner, tags: [NostrKit.Tag] = []) -> Event {
    author.sign(createdAt: second, kind: 1, tags: tags, content: text)
  }

  static func repost(_ second: Int64, of post: Event, by author: TestSigner) -> Event {
    author.sign(createdAt: second, kind: 6, tags: [["e", post.id.hex], ["p", post.pubkey.hex]], content: "")
  }

  static func found(_ text: String, in scope: SearchScope, of events: [Event]) async throws -> [EventID] {
    let feed = SearchFeed(store: Store(events), scope: scope)
    return try await feed.posts(#require(SearchWords(text))).page.events.map(\.id)
  }

  /// Only what the person wrote: neither others' posts with the words nor what they reposted, also of what a relay sent.
  @Test func aPersonsPostsAreSearchedAlone() async throws {
    let own = [Self.note(500, "tea at home", by: Self.alice), Self.note(100, "Tea, long ago", by: Self.alice)]
    let others = [Self.note(400, "tea for two", by: Self.bob)]
    let scope = SearchScope(postsOf: Self.alice.publicKey)
    let events =
      own + others + [Self.note(300, "coffee", by: Self.alice), Self.repost(600, of: others[0], by: Self.alice)]
    #expect(try await Self.found("tea", in: scope, of: events) == own.map(\.id))
    let feed = SearchFeed(store: Store([]), scope: scope)
    #expect(try await feed.found(others + own).events == own, "a relay sends what it likes")

    let questions = scope.questions("tea")
    #expect(questions.map(\.authors) == [[Self.alice.publicKey]] && questions.map(\.search) == ["tea"])
    #expect(questions.map(\.kinds) == [[1]] && questions.map(\.recordsCoverage) == [false])
  }

  /// A timeline's own posts with the words: of the people it shows, a repost as the post it is about, and only what its
  /// conditions let through. A muted person's reposts bring nothing.
  @Test func aTimelineIsSearchedAsItShows() async throws {
    let stranger = Self.note(50, "tea from a stranger https://media.example.com/tea.jpg", by: Self.carol)
    let other = Self.note(40, "more tea https://media.example.com/more.jpg", by: Self.carol)
    let plain = Self.note(400, "tea without a picture", by: Self.alice)
    let picture = Self.note(300, "tea https://media.example.com/cup.jpg", by: Self.alice)
    let events = [
      stranger, other, plain, picture, Self.repost(500, of: stranger, by: Self.alice),
      Self.repost(450, of: other, by: Self.bob),
      Self.note(600, "my dinner https://media.example.com/a.jpg", by: Self.me),
    ]
    let people = [Self.me, Self.alice, Self.bob].map(\.publicKey)
    let home = HomeFeed(store: Store(events), authors: people).scope
    #expect(try await Self.found("tea", in: home, of: events) == [stranger, other, plain, picture].map(\.id))
    #expect(home.isOnRelays && home.questions("tea").map(\.authors) == [people])

    let media = HomeFeed(store: Store(events), authors: people, condition: HomeCondition(.media)).scope
    #expect(try await Self.found("tea", in: media, of: events) == [stranger, other, picture].map(\.id))
    let finds = [plain, picture, stranger]
    #expect(try await SearchFeed(store: Store([]), scope: media).found(finds).events == [picture])

    let muted = MuteRules(
      [MuteItem(kind: .person, value: Self.bob.publicKey.hex)], account: Self.me.publicKey, at: 0, version: 1)
    let feed = SearchFeed(store: Store(events), mutes: muted, scope: media)
    #expect(try await feed.posts(#require(SearchWords("tea"))).page.events.map(\.id) == [stranger.id, picture.id])

    let reposts = HomeFeed(store: Store(events), authors: people, condition: HomeCondition(.reposts)).scope
    #expect(try await Self.found("tea", in: reposts, of: events) == [stranger.id, other.id])
    #expect(!reposts.isOnRelays, "the words are not in the repost")
    #expect(try await Self.found("tea", in: HomeFeed(store: Store(events), authors: []).scope, of: events).isEmpty)
  }

  /// A hashtag's timeline takes everybody's posts with the tag, and a relay is asked for the tag with the words.
  @Test func aHashtagsTimelineIsSearchedByItsTag() async throws {
    let tagged = Self.note(300, "tea #nostr", by: Self.carol, tags: [["t", "nostr"]])
    let events = [tagged, Self.note(200, "tea", by: Self.carol)]
    let scope = HomeFeed(store: Store(events), authors: [], subject: .hashtags(["nostr"])).scope
    #expect(try await Self.found("tea", in: scope, of: events) == [tagged.id])
    let questions = scope.questions("tea")
    #expect(questions.map(\.tags) == [["t": ["nostr"]]] && questions.map(\.authors) == [[]])
    #expect(try await SearchFeed(store: Store([]), scope: scope).found(events).events == [tagged])
  }

  /// Who follows many is asked about in pieces, each of which a relay's message holds, and nobody is left out.
  @Test func manyPeopleAreAskedForInPieces() throws {
    let people = try (1...1_100).map { number in
      let hex = String(number, radix: 16)
      return try #require(PublicKey(hex: String(repeating: "0", count: 64 - hex.count) + hex))
    }
    let pieces = HomeFeed(store: Store([]), authors: people).scope.questions("tea").map(\.authors)
    #expect(pieces.map(\.count) == [500, 500, 100] && pieces.flatMap(\.self) == people)
  }

  /// Everything typed there is words, a name of somebody too; a private key is refused as anywhere.
  @Test func theFieldOfAListTakesWordsAlone() throws {
    let npub = try NIP19Entity.npub(Self.alice.publicKey).bech32()
    for text in ["#nostr", "alice@example.com", npub, "two words"] {
      #expect(SearchTerm(wordsOf: text) == SearchWords(text).map(SearchTerm.words), "\(text)")
      #expect(SearchTerm.askable(text, inList: true) == text)
    }
    #expect(SearchTerm(wordsOf: "  ") == .empty)
    let secret = "nsec1" + String(repeating: "q", count: 58)
    #expect(SearchTerm(wordsOf: "my key \(secret)") == .privateKey)
    for text in [secret, String(repeating: "0f", count: 32)] {
      #expect(SearchTerm.askable(text, inList: true) == nil)
    }
  }

  /// The relays the person writes to, as their stored list has them.
  @Test func thePersonsRelaysAreThoseTheyWriteTo() async throws {
    let list = Self.alice.sign(
      createdAt: 100, kind: 10_002,
      tags: [["r", "wss://writes.example.com", "write"], ["r", "wss://reads.example.com", "read"]], content: "")
    let feed = SearchFeed(store: Store([list]), scope: SearchScope(postsOf: Self.alice.publicKey))
    #expect(try await feed.personsRelays() == [RelayURL("wss://writes.example.com")])
    #expect(try await SearchFeed(store: Store([list])).personsRelays().isEmpty)
  }
}
