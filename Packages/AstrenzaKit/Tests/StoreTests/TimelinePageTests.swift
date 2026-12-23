import AstrenzaCore
import Foundation
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import Store

/// The keyset pages and counts of a timeline window read (decision 0005, section 6) on SQLite: the plans they run, and
/// the same answers as `InMemoryStore`.
@Suite(.serialized)
struct TimelinePageTests {
  static var homeFilter: Filter { Filter(authors: HomeQueryTests.authors.map(\.publicKey), kinds: [1, 6]) }

  /// A cursor in the middle of the store's week, on an id inside the bulk rows' range.
  static func middleCursor() throws -> TimelineCursor {
    TimelineCursor(createdAt: 1_700_000_000 - 3 * 86_400, id: try #require(EventID(hex: String(format: "%064x", 700))))
  }

  /// The store the plans are read on: without statistics, as the app keeps it, and with the statistics `ANALYZE`
  /// collects, under which SQLite would walk the time index for a count unless told otherwise.
  static func planStore(analyzed: Bool) throws -> (GRDBStore, URL) {
    let (store, url) = try HomeQueryTests.makeStore(perAuthor: 5, otherEvents: 2_000)
    if analyzed { try store.database.write { try $0.execute(sql: "ANALYZE") } }
    return (store, url)
  }

  @Test(arguments: [false, true])
  func pagesSeekTheTimeIndexBothWaysAndSortNothing(analyzed: Bool) throws {
    let middle = try Self.middleCursor()
    let (store, url) = try Self.planStore(analyzed: analyzed)
    defer { try? FileManager.default.removeItem(at: url) }
    for direction in [TimelineDirection.older, .newer] {
      for inclusive in [false, true] {
        let query = try GRDBStore.pageQuery(
          Self.homeFilter, from: middle, direction: direction, inclusive: inclusive, limit: 100)
        let plan = try HomeQueryTests.plan(store, sql: query.sql, arguments: query.arguments)
        #expect(plan.contains("SEARCH event USING INDEX event_by_time (created_at"), "\(direction): \(plan)")
        #expect(!plan.contains("TEMP B-TREE"), "\(direction): \(plan)")
        let page = try store.timelinePage(
          matching: Self.homeFilter, from: middle, direction: direction, inclusive: inclusive, limit: 100)
        #expect(page.count == 100)
      }
      let fromEnd = try GRDBStore.pageQuery(
        Self.homeFilter, from: nil, direction: direction, inclusive: false, limit: 1)
      let plan = try HomeQueryTests.plan(store, sql: fromEnd.sql, arguments: fromEnd.arguments)
      #expect(plan.contains("event_by_time") && !plan.contains("TEMP B-TREE"), "\(direction) from the end: \(plan)")
    }
  }

  /// The events that name one person are few among everything newer: on the time index a page of them reads the store.
  @Test(arguments: [false, true])
  func aPageByTagReadsTheTagIndex(analyzed: Bool) throws {
    let (store, url) = try Self.planStore(analyzed: analyzed)
    defer { try? FileManager.default.removeItem(at: url) }
    let filter = Filter(kinds: [1, 6, 7], tagValues: ["p": [String(repeating: "a", count: 64)]], since: 1_600_000_000)
    for cursor in [nil, try Self.middleCursor()] {
      let query = try GRDBStore.pageQuery(filter, from: cursor, direction: .older, inclusive: false, limit: 100)
      let plan = try HomeQueryTests.plan(store, sql: query.sql, arguments: query.arguments)
      #expect(plan.contains("event_tag_by_value") && plan.contains("SEARCH event USING INTEGER PRIMARY KEY"), "\(plan)")
      #expect(!plan.contains("event_by_time") && !plan.contains("SCAN event"), "\(plan)")
    }
  }

  @Test(arguments: [false, true])
  func countsSeekTheAuthorIndexBetweenTheirBounds(analyzed: Bool) throws {
    let middle = try Self.middleCursor()
    let (store, url) = try Self.planStore(analyzed: analyzed)
    defer { try? FileManager.default.removeItem(at: url) }
    let upper = TimelineCursor(createdAt: middle.createdAt + 86_400, id: middle.id)
    let lower = TimelineCursor(createdAt: middle.createdAt - 86_400, id: middle.id)
    let unread = try #require(UnreadRange(upper: middle, lower: lower))
    struct Shape {
      let name: String
      let range: TimelineRange
      let marker: TimelineCursor?
      let unread: UnreadRange?
    }
    let between = TimelineRange(upper: upper, lower: lower)
    let shapes = [
      Shape(name: "between", range: between, marker: nil, unread: nil),
      Shape(name: "between, above the marker", range: between, marker: middle, unread: nil),
      Shape(name: "above the marker", range: TimelineRange(), marker: middle, unread: nil),
      Shape(name: "inside the range", range: TimelineRange(), marker: nil, unread: unread),
      Shape(name: "above the marker or inside the range", range: TimelineRange(), marker: upper, unread: unread),
      Shape(name: "between, above the marker or inside the range", range: between, marker: upper, unread: unread),
    ]
    for shape in shapes {
      let name = shape.name
      let query = try GRDBStore.countQuery(
        Self.homeFilter, between: shape.range, newerThan: shape.marker, unreadRange: shape.unread, cap: 1_000)
      let plan = try HomeQueryTests.plan(store, sql: query.sql, arguments: query.arguments)
      // With statistics SQLite seeks each author and reads their few posts, which is cheaper than more seeks.
      let seek = analyzed ? "(pubkey=?)" : "(pubkey=? AND kind=? AND created_at>"
      #expect(plan.contains("SEARCH event USING INDEX event_by_author " + seek), "\(name): \(plan)")
      #expect(plan.contains("deletion_by_id"), "\(name): \(plan)")
      #expect(!plan.contains("TEMP B-TREE"), "\(name): \(plan)")
    }
  }

  /// The same seeded events and deletions in both stores give the same pages and counts, for random filters, cursors,
  /// ranges, markers, limits and caps.
  @Test(arguments: [1, 2, 3, 4, 5] as [UInt64])
  func theReadsAnswerLikeTheInMemoryStore(seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    let events = Synthetic.events(&random, count: 120)
    let verified = Synthetic.verified(events)
    var memory = InMemoryStore()
    let store = try GRDBStore()
    _ = memory.insert(verified, from: nil)
    _ = try store.insert(verified, from: nil)
    func cursor() -> TimelineCursor? {
      switch random.int64(in: 0...4) {
      case 0: nil
      case 1: TimelineCursor(createdAt: 1_000 + random.int64(in: -1...31), id: events[Synthetic.pick(&random, 120)].id)
      default: TimelineCursor(events[Synthetic.pick(&random, events.count)])
      }
    }
    for _ in 0..<300 {
      let filter = Synthetic.filter(&random, events: events)
      let from = cursor()
      let direction: TimelineDirection = random.int64(in: 0...1) == 0 ? .older : .newer
      let inclusive = random.int64(in: 0...1) == 0
      let limit = Int(random.int64(in: -1...40))
      let expected = memory.timelinePage(
        matching: filter, from: from, direction: direction, inclusive: inclusive, limit: limit)
      let page = try store.timelinePage(
        matching: filter, from: from, direction: direction, inclusive: inclusive, limit: limit)
      #expect(page == expected, "seed \(seed): \(filter) \(String(describing: from)) \(direction) \(inclusive)")
      let range = TimelineRange(upper: cursor(), lower: cursor())
      let marker = cursor()
      let unread = cursor().flatMap { upper in cursor().flatMap { UnreadRange(upper: upper, lower: $0) } }
      let cap = Int(random.int64(in: -1...60))
      #expect(
        try store.timelineCount(matching: filter, between: range, newerThan: marker, unreadRange: unread, cap: cap)
          == memory.timelineCount(matching: filter, between: range, newerThan: marker, unreadRange: unread, cap: cap),
        "seed \(seed): \(filter) \(range) \(String(describing: marker)) \(String(describing: unread)) \(cap)")
    }
  }

  /// The marker of the read state is the row today's reading position reads and writes.
  @Test func theReadStateMarkerIsTheTimelinesReadMarker() throws {
    let middle = try Self.middleCursor()
    let store = try GRDBStore()
    let account = TestSigner(label: "timeline-page-account").publicKey
    let marker = TimelineCursor(createdAt: 900, id: middle.id)
    try store.saveReadState(TimelineReadState(marker: marker), account: account, timeline: "home")
    #expect(try store.readMarker(account: account, timeline: "home") == ReadMarker(eventID: marker.id, createdAt: 900))
    try store.saveReadMarker(ReadMarker(eventID: marker.id, createdAt: 950), account: account, timeline: "home")
    #expect(try store.readState(account: account, timeline: "home").marker?.createdAt == 950)
  }

  /// A save that fails part way leaves the stored state as it was: one transaction.
  @Test func aFailedSaveLeavesTheReadStateWhole() throws {
    let middle = try Self.middleCursor()
    let store = try GRDBStore()
    let account = TestSigner(label: "timeline-page-account").publicKey
    let id = middle.id
    let first = TimelineReadState(
      marker: TimelineCursor(createdAt: 900, id: id),
      unreadRange: UnreadRange(
        upper: TimelineCursor(createdAt: 500, id: id), lower: TimelineCursor(createdAt: 400, id: id)))
    try store.saveReadState(first, account: account, timeline: "home")
    try store.database.write { db in
      try db.execute(
        sql: """
          CREATE TEMP TRIGGER refuse_lower BEFORE INSERT ON read_marker WHEN NEW.timeline = 'home/unread-lower'
          BEGIN SELECT RAISE(ABORT, 'refused'); END
          """)
    }
    let second = TimelineReadState(
      marker: TimelineCursor(createdAt: 950, id: id),
      unreadRange: UnreadRange(
        upper: TimelineCursor(createdAt: 600, id: id), lower: TimelineCursor(createdAt: 300, id: id)))
    #expect(throws: DatabaseError.self) { try store.saveReadState(second, account: account, timeline: "home") }
    #expect(try store.readState(account: account, timeline: "home") == first)
  }

  /// Half a range (a row written by something else, or ends out of order) reads as no range, never as a trap.
  @Test func halfARangeReadsAsNone() throws {
    let middle = try Self.middleCursor()
    let store = try GRDBStore()
    let account = TestSigner(label: "timeline-page-account").publicKey
    let id = middle.id
    try store.saveReadMarker(ReadMarker(eventID: id, createdAt: 500), account: account, timeline: "home/unread-upper")
    #expect(try store.readState(account: account, timeline: "home") == TimelineReadState())
    try store.saveReadMarker(ReadMarker(eventID: id, createdAt: 600), account: account, timeline: "home/unread-lower")
    #expect(try store.readState(account: account, timeline: "home") == TimelineReadState())
    try store.database.write { db in
      try db.execute(sql: "UPDATE read_marker SET created_at = 'late' WHERE timeline = 'home/unread-lower'")
    }
    #expect(throws: GRDBStoreError.self) { try store.readState(account: account, timeline: "home") }
  }
}
