import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import Store

/// What the store keeps of a search a timeline goes on with (decision 0005, section 4).
struct SearchNotesTests {
  static let account = TestSigner(label: "search-account").publicKey
  static let author = TestSigner(label: "search-author")
  static let relays = [RelayURL("wss://search-a.example"), RelayURL("wss://search-b.example")]
  static let posts = (1...3).map { author.sign(createdAt: Int64($0) * 100, kind: 1, content: "post \($0)") }

  static func search(_ words: String) throws -> TimelineSearch {
    try #require(TimelineSearch(Filter(kinds: [1], search: words), of: account))
  }

  static func shown(_ search: TimelineSearch, by relays: [RelayURL], in store: GRDBStore) throws -> [Int64] {
    let sent = SentFilter(search.shape.filter, by: Set(relays), for: search)
    let page = try store.timelinePage(matching: sent, from: nil, direction: .older, inclusive: false, limit: 10)
    #expect(try store.sent(posts.map(\.id), as: sent) == Set(page.map(\.id)))
    return page.map(\.createdAt)
  }

  static func covered(_ search: TimelineSearch, in store: GRDBStore) throws -> [ClosedRange<Int64>] {
    try store.completedIntervals(relay: relays[0], shape: search.shape, account: account)
  }

  private static func find(
    _ found: [Event], for search: TimelineSearch, on relay: RelayURL = relays[0], in store: GRDBStore
  ) throws {
    let events = try found.map { try #require(VerifiedEvent(verifying: $0)) }
    _ = try store.insert(events, from: relay, noting: found.map(\.id), for: search)
  }

  /// A post belongs to the search a relay sent it for, there and nowhere else, also one that was stored before.
  @Test func aFindIsShownForItsSearchAlone() throws {
    let store = try GRDBStore()
    let (cats, dogs) = (try Self.search("cats"), try Self.search("dogs"))
    for search in [cats, dogs] { try store.noteSearch(search, on: Self.relays) }
    _ = try store.ingest(Self.posts, from: Self.relays[0])
    #expect(try Self.shown(cats, by: Self.relays, in: store).isEmpty, "it came for something else")
    try Self.find([Self.posts[0], Self.posts[2]], for: cats, in: store)
    try Self.find([Self.posts[2]], for: dogs, on: Self.relays[1], in: store)
    #expect(try Self.shown(cats, by: [Self.relays[0]], in: store) == [300, 100])
    #expect(try Self.shown(cats, by: [Self.relays[1]], in: store).isEmpty)
    #expect(try Self.shown(dogs, by: Self.relays, in: store) == [300])
  }

  /// Nothing stays of a search no timeline has any more, and nothing late comes for it; the posts stay, and so does
  /// what another timeline found. Asked for again, it starts from nothing.
  @Test func whatNoTimelineAsksForGoes() throws {
    let store = try GRDBStore()
    let (cats, dogs) = (try Self.search("cats"), try Self.search("dogs"))
    let claim = { (search: TimelineSearch) in
      try store.recordCompleted(
        CoverageInterval(relay: Self.relays[0], shape: search.shape, since: 0, until: 500), account: Self.account)
    }
    for search in [cats, dogs] {
      try store.noteSearch(search, on: Self.relays)
      try Self.find(Self.posts, for: search, in: store)
      try claim(search)
    }
    try store.dropSearches(of: Self.account, besides: [dogs: [Self.relays[0]]])
    try Self.find([Self.posts[1]], for: cats, in: store)
    try claim(cats)
    #expect(try Self.shown(dogs, by: Self.relays, in: store) == [300, 200, 100])
    #expect(try Self.covered(dogs, in: store) == [0...500])
    try store.noteSearch(cats, on: Self.relays)
    #expect(try Self.shown(cats, by: Self.relays, in: store).isEmpty && Self.covered(cats, in: store).isEmpty)
    #expect(try Self.posts.allSatisfy { try store.event(id: $0.id) != nil })
  }

  /// A clean-up takes a find like any post, and the search is not taken for read where one of its finds went.
  @Test func aCleanUpTakesTheNoteAndWhatWasClaimed() throws {
    let store = try GRDBStore()
    let (cats, dogs) = (try Self.search("cats"), try Self.search("dogs"))
    for (search, found) in [(cats, [Self.posts[0], Self.posts[2]]), (dogs, [Self.posts[2]])] {
      try store.noteSearch(search, on: Self.relays)
      try Self.find(found, for: search, in: store)
      try store.recordCompleted(
        CoverageInterval(relay: Self.relays[0], shape: search.shape, since: 0, until: 500), account: Self.account)
    }
    _ = try store.evict(RetentionPolicy(before: 250, accounts: [Self.account]))
    #expect(try Self.shown(cats, by: Self.relays, in: store) == [300])
    #expect(try Self.covered(cats, in: store) == [101...500])
    #expect(try Self.covered(dogs, in: store) == [0...500], "none of its finds went")
    let notes = try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM search_found") }
    #expect(notes == 2)
  }
}
