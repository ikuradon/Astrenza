import AstrenzaCore
import Foundation
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import Store

/// The home timeline's first query (decision 0002, M2b-6b): about 300 followed authors, kinds 1 and 6, the newest 100,
/// on a store file holding a week of synthetic home history and other events.
@Suite(.serialized)
struct HomeQueryTests {
  static let authorCount = 300
  /// One signed event per author; the bulk rows reuse its JSON (the query decodes it, the rows differ in their columns).
  static let authors = (0..<authorCount).map { TestSigner(label: "home-query-author-\($0)") }
  static let others = (0..<50).map { TestSigner(label: "home-query-other-\($0)") }

  /// A store file with `perAuthor` notes and reposts per followed author over a week, and `otherEvents` reactions and
  /// notes of authors not followed.
  static func makeStore(perAuthor: Int, otherEvents: Int, othersNewer: Bool = false) throws -> (GRDBStore, URL) {
    let url = FileManager.default.temporaryDirectory.appending(path: "home-query-\(UUID().uuidString).sqlite")
    let store = try GRDBStore(path: url.path)
    var random = SeededRandom(seed: 6_2)
    let week: Int64 = 7 * 86_400
    let now: Int64 = 1_700_000_000
    let authorJSON = authors.map { Data($0.sign(createdAt: now, kind: 1, content: "home query note").rawJSON) }
    let otherJSON = others.map { Data($0.sign(createdAt: now, kind: 7, content: "+").rawJSON) }
    try store.database.write { db in
      let statement = try db.makeStatement(
        sql: "INSERT INTO event (id, pubkey, kind, created_at, replace_key, raw_json) VALUES (?, ?, ?, ?, NULL, ?)")
      var serial = 0
      func insert(pubkey: String, kind: Int, json: Data, newer: Bool = false) throws {
        serial += 1
        let createdAt = newer ? now + random.int64(in: 1...3600) : now - random.int64(in: 0...week)
        try statement.execute(arguments: [String(format: "%064x", serial), pubkey, kind, createdAt, json])
      }
      for (index, author) in authors.enumerated() {
        for _ in 0..<perAuthor {
          try insert(pubkey: author.publicKey.hex, kind: random.int64(in: 0...4) == 0 ? 6 : 1, json: authorJSON[index])
        }
      }
      for _ in 0..<otherEvents {
        let index = Int(random.int64(in: 0...Int64(others.count - 1)))
        let kind = random.int64(in: 0...1) == 0 ? 7 : 1
        try insert(pubkey: others[index].publicKey.hex, kind: kind, json: otherJSON[index], newer: othersNewer)
      }
    }
    return (store, url)
  }

  static var homeFilter: Filter { Filter(authors: authors.map(\.publicKey), kinds: [1, 6], limit: 100) }

  static func plan(_ store: GRDBStore, sql: String, arguments: StatementArguments) throws -> String {
    try store.database.read { db in
      try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: arguments)
        .map { $0["detail"] as String }.joined(separator: " | ")
    }
  }

  /// Median wall time of `runs` reads, in milliseconds.
  static func median(runs: Int = 21, _ body: () throws -> Void) rethrows -> Double {
    var times: [Double] = []
    for _ in 0..<runs {
      let start = ContinuousClock.now
      try body()
      let elapsed = ContinuousClock.now - start
      times.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1e3)
    }
    return times.sorted()[runs / 2]
  }

  /// The home read walks the time index and sorts nothing, and lists what `events(matching:)` lists.
  @Test func homeReadWalksTheTimeIndex() throws {
    let (store, url) = try Self.makeStore(perAuthor: 5, otherEvents: 2_000)
    defer { try? FileManager.default.removeItem(at: url) }
    let query = try GRDBStore.query(Self.homeFilter, index: "event_by_time")
    let plan = try Self.plan(store, sql: query.sql, arguments: query.arguments)
    #expect(plan.contains("event_by_time"), "\(plan)")
    #expect(!plan.contains("TEMP B-TREE"), "\(plan)")
    let page = try store.timelineEvents(matching: Self.homeFilter)
    #expect(page.count == 100)
    #expect(page == (try store.events(matching: Self.homeFilter)))
  }

  /// The numbers recorded in decision 0002 (M2b-6b). Large stores, so it runs only when asked:
  /// `ASTRENZA_MEASURE_HOME_QUERY=1 swift test --filter HomeQueryTests`. It prints and asserts no timing.
  @Test(
    .enabled(if: ProcessInfo.processInfo.environment["ASTRENZA_MEASURE_HOME_QUERY"] != nil),
    arguments: [(150, 20_000, false), (1_000, 100_000, false), (150, 100_000, true)])
  func measureHomeQuery(perAuthor: Int, otherEvents: Int, othersNewer: Bool) throws {
    let (store, url) = try Self.makeStore(perAuthor: perAuthor, otherEvents: otherEvents, othersNewer: othersNewer)
    defer { try? FileManager.default.removeItem(at: url) }
    let query = try GRDBStore.query(Self.homeFilter)
    let plan = try Self.plan(store, sql: query.sql, arguments: query.arguments)
    var count = 0
    let time = try Self.median { count = try store.events(matching: Self.homeFilter).count }
    #expect(count == 100)
    let timeQuery = try GRDBStore.query(Self.homeFilter, index: "event_by_time")
    let timePlan = try Self.plan(store, sql: timeQuery.sql, arguments: timeQuery.arguments)
    let timeTime = try Self.median { count = try store.timelineEvents(matching: Self.homeFilter).count }
    #expect(count == 100)
    print(
      "home query \(perAuthor) per author, \(otherEvents) others (newer \(othersNewer)): "
        + "events(matching:) \(String(format: "%.2f", time)) ms, plan [\(plan)]; "
        + "timelineEvents \(String(format: "%.2f", timeTime)) ms, plan [\(timePlan)]")
  }
}
