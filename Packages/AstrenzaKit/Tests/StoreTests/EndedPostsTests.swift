import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Synchronization
import Testing

@testable import Store

/// Posts their writers gave an end (NIP-40; docs/spec.md, "Relays and data" and "Storage").
struct EndedPostsTests {
  private static let writer = TestSigner(label: "ended-writer")
  private static let account = TestSigner(label: "ended-account").publicKey
  private static let relay = RelayURL("wss://ended.example")
  private static let start: Int64 = 1_700_000_000

  /// The time a store goes by.
  private final class Time: Sendable {
    let second = Mutex(EndedPostsTests.start)
    func pass(_ seconds: Int64) { second.withLock { $0 += seconds } }
  }

  private let time = Time()
  private let store: GRDBStore

  init() throws {
    store = try GRDBStore(now: { [time] in time.second.withLock(\.self) })
  }

  private func event(_ content: String, kind: Int = 1, tags: [NostrKit.Tag] = [], endsIn seconds: Int64?) -> Event {
    let end = seconds.map { [["expiration", String(Self.start + $0)] as NostrKit.Tag] } ?? []
    return Self.writer.sign(createdAt: Self.start - 100, kind: kind, tags: end + tags, content: content)
  }

  private func insert(_ events: [Event]) throws -> InsertResult {
    try store.insert(events.map { try #require(VerifiedEvent(verifying: $0)) }, from: Self.relay)
  }

  @Test func whatHasEndedDoesNotComeIn() throws {
    let (ended, open) = (event("ended", endsIn: 0), event("open", endsIn: 1))
    let pictures = event("ended pictures", kind: 20, endsIn: 0)
    let result = try insert([ended, pictures, open])
    #expect(Set(result.ended) == [ended.id, pictures.id] && result.inserted == [open.id])
    #expect(try store.event(id: ended.id) == nil && store.relays(seen: ended.id).isEmpty)
    #expect(try store.events(matching: Filter()) == [open])
  }

  /// Nothing lists or counts it from its end on. Who still sees it may ask for it.
  @Test func aPostIsListedUntilItsEnd() throws {
    let (short, long) = (event("short", endsIn: 60), event("long", endsIn: nil))
    _ = try insert([short, long])
    func listed() throws -> [Set<EventID>] {
      let filter = Filter(authors: [Self.writer.publicKey], kinds: [1])
      return try [
        store.events(matching: filter), store.timelineEvents(matching: Filter(kinds: [1], limit: 10)),
        store.timelinePage(matching: filter, from: nil, direction: .older, inclusive: false, limit: 10),
        store.timelinePage(
          matching: SentFilter(filter, by: [Self.relay]), from: nil, direction: .older, inclusive: false,
          limit: 10),
      ].map { Set($0.map(\.id)) }
    }
    func count() throws -> Int {
      try store.timelineCount(
        matching: Filter(authors: [Self.writer.publicKey], kinds: [1]), between: TimelineRange(), newerThan: nil,
        unreadRange: nil, cap: 10)
    }
    #expect(try listed().allSatisfy { $0 == [short.id, long.id] } && count() == 2)
    time.pass(60)
    #expect(try listed().allSatisfy { $0 == [long.id] } && count() == 1)
    #expect(try store.event(id: short.id) == short)
  }

  /// The tag counts for posts and what is about them: somebody's profile, follow list, deletion or message is not lost
  /// for it. An end that is no number is none.
  @Test func whatIsNoPostHasNoEnd() throws {
    let events =
      [0, 3, 4, 5, 1059, 10_002].map { event("kind \($0)", kind: $0, endsIn: -10) }
      + ["", "soon", "99999999999999999999"].map { event("ends \($0)", tags: [["expiration", $0]], endsIn: nil) }
    #expect(try insert(events).inserted.count == events.count)
    time.pass(1_000)
    #expect(try store.events(matching: Filter()).count == events.count)
    #expect(try store.dropEnded() == 0)
  }

  /// A clean-up drops what has ended with all that hangs on it, but not what a screen shows, nor where somebody stopped
  /// reading: when that was written says where the list opens.
  @Test func aCleanUpDropsWhatHasEnded() throws {
    let events = [
      event("ended", tags: [["t", "gone"]], endsIn: 60), event("read", endsIn: 60), event("open", endsIn: 999),
      event("shown", endsIn: 60),
    ]
    _ = try insert(events)
    try store.saveAnchor(TimelineAnchor(eventID: events[1].id, offset: 0), account: Self.account, timeline: "home")
    #expect(try store.dropEnded() == 0)
    time.pass(60)
    #expect(try store.dropEnded(but: [events[3].id]) == 1)
    #expect(try events.map { try store.event(id: $0.id) != nil } == [false, true, true, true])
    #expect(try store.relays(seen: events[0].id).isEmpty)
    let rows = try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event_end") }
    #expect(rows == 3)
    #expect(try store.dropEnded() == 1 && store.event(id: events[3].id) == nil)
  }
}
