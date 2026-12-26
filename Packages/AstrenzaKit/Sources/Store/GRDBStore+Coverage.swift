import GRDB
import NostrKit
import RelayCore
import StoreCore

extension GRDBStore: CoverageStore {
  public func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) throws {
    try database.write { try Self.recordFilterShape(shape, relay: relay, account: account, in: $0) }
  }

  public func filterShapes(relay: RelayURL, account: PublicKey) throws -> Set<FilterShape> {
    try database.read { try Self.filterShapes(relay: relay, account: account, in: $0) }
  }

  /// Merges the interval with the stored ones of its account, relay and shape (overlapping and adjacent ones become
  /// one) in one transaction.
  public func recordCompleted(_ interval: CoverageInterval, account: PublicKey) throws {
    try database.write { try Self.recordCompleted(interval, account: account, in: $0) }
  }

  public func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) throws
    -> [ClosedRange<Int64>]
  {
    try database.read { try Self.completedIntervals(relay: relay, shape: shape, account: account, in: $0) }
  }

  public func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) throws {
    try database.write { try Self.withdrawCompleted(interval, account: account, in: $0) }
  }

  static func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey, in db: Database) throws {
    guard try keeps(shape, relay: relay, account: account, in: db) else { return }
    try db.execute(
      sql: "INSERT OR IGNORE INTO filter_shape (account, relay, shape) VALUES (?, ?, ?)",
      arguments: [account.hex, relay.string, try text(of: shape)])
  }

  static func filterShapes(relay: RelayURL, account: PublicKey, in db: Database) throws -> Set<FilterShape> {
    let texts = try String.fetchAll(
      db, sql: "SELECT shape FROM filter_shape WHERE account = ? AND relay = ?", arguments: [account.hex, relay.string])
    return Set(try texts.map(shape))
  }

  static func recordCompleted(_ interval: CoverageInterval, account: PublicKey, in db: Database) throws {
    guard interval.since <= interval.until,
      try keeps(interval.shape, relay: interval.relay, account: account, in: db)
    else { return }
    let key = CoverageKey(account: account.hex, relay: interval.relay.string, shape: try text(of: interval.shape))
    let ranges = try ranges(key, in: db) + [interval.since...interval.until]
    try replaceRanges(key, with: ClosedRange.merged(ranges), in: db)
  }

  static func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey, in db: Database) throws
    -> [ClosedRange<Int64>]
  {
    let key = CoverageKey(account: account.hex, relay: relay.string, shape: try text(of: shape))
    return try ranges(key, in: db)
  }

  /// Cuts the interval from every stored shape of the relay that may hold its events, in one transaction. A stored
  /// shape that does not decode is cut too: it cannot be told apart, and a withdrawal only ever removes coverage.
  static func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey, in db: Database) throws {
    guard interval.since <= interval.until else { return }
    let texts = try String.fetchAll(
      db, sql: "SELECT DISTINCT shape FROM coverage WHERE account = ? AND relay = ?",
      arguments: [account.hex, interval.relay.string])
    for text in texts {
      if let shape = try? shape(text), !shape.mayShareEvents(with: interval.shape) { continue }
      let key = CoverageKey(account: account.hex, relay: interval.relay.string, shape: text)
      let ranges = try ranges(key, in: db)
      let kept = ClosedRange.cutting(interval.since...interval.until, from: ranges)
      if kept != ranges { try replaceRanges(key, with: kept, in: db) }
    }
  }

  /// One account, relay and shape (the shape as its filter JSON, as stored).
  struct CoverageKey: Hashable, Sendable {
    let account: String
    let relay: String
    let shape: String

    var arguments: StatementArguments { [account, relay, shape] }
  }

  static func ranges(_ key: CoverageKey, in db: Database) throws -> [ClosedRange<Int64>] {
    try Row.fetchAll(
      db, sql: "SELECT since, until FROM coverage WHERE account = ? AND relay = ? AND shape = ? ORDER BY since",
      arguments: key.arguments
    ).map { row in (row["since"] as Int64)...(row["until"] as Int64) }
  }

  static func replaceRanges(_ key: CoverageKey, with ranges: [ClosedRange<Int64>], in db: Database) throws {
    try db.execute(sql: "DELETE FROM coverage WHERE account = ? AND relay = ? AND shape = ?", arguments: key.arguments)
    let statement = try db.cachedStatement(
      sql: "INSERT INTO coverage (account, relay, shape, since, until) VALUES (?, ?, ?, ?, ?)")
    for range in ranges {
      try statement.execute(arguments: key.arguments + [range.lowerBound, range.upperBound])
    }
  }

  /// The stored form of a shape: its filter JSON (sorted lists, stable key order).
  static func text(of shape: FilterShape) throws -> String {
    guard let text = String(validating: try shape.filter.jsonBytes(), as: UTF8.self) else {
      throw GRDBStoreError.undecodable("filter shape: not UTF-8")
    }
    return text
  }

  static func shape(_ text: String) throws -> FilterShape {
    do {
      return try Filter(json: Array(text.utf8)).shape
    } catch {
      throw GRDBStoreError.undecodable("filter shape: \(error)")
    }
  }
}

/// What was read from some relays for an account, as one read finds it (`GRDBStore.storedCoverage(account:relays:)`).
public struct StoredCoverage: Hashable, Sendable {
  public private(set) var intervals: [CoverageInterval] = []
  /// The relays with a stored shape that does not decode, and why: `intervals` has nothing of theirs.
  public private(set) var unreadable: [RelayURL: String] = [:]
  /// What clean-ups by age cut of it, by relay.
  public private(set) var cuts: [RelayURL: CutCoverage] = [:]

  /// The relays' recorded shapes with their completed intervals. Not shape by shape as `filterShapes` and
  /// `completedIntervals` read them: Home records a shape for each person on each of their relays, and a start would
  /// wait for thousands of reads.
  init(of relays: [RelayURL], account: PublicKey, in db: Database) throws {
    let rows = try Row.fetchCursor(
      db,
      sql: """
        SELECT relay, shape, since, until FROM filter_shape LEFT JOIN coverage USING (account, relay, shape)
        WHERE account = ? AND relay IN (\(databaseQuestionMarks(count: relays.count)))
        """, arguments: StatementArguments([account.hex] + relays.map(\.string)))
    // Several relays are asked for the same.
    var shapes: [String: Result<FilterShape, any Error>] = [:]
    while let row = try rows.next() {
      let (relay, text) = (RelayURL(row[0] as String), row[1] as String)
      let shape = shapes[text] ?? Result { try GRDBStore.shape(text) }
      shapes[text] = shape
      switch shape {
      case .failure(let error): unreadable[relay] = "\(error)"
      case .success(let shape):
        guard let since = row[2] as Int64?, let until = row[3] as Int64? else { continue }
        intervals.append(CoverageInterval(relay: relay, shape: shape, since: since, until: until))
      }
    }
    if !unreadable.isEmpty { intervals.removeAll { unreadable[$0.relay] != nil } }
    cuts = try GRDBStore.cutCoverage(relays: relays.filter { unreadable[$0] == nil }, account: account, in: db)
  }
}

extension GRDBStore {
  public func storedCoverage(account: PublicKey, relays: [RelayURL]) throws -> StoredCoverage {
    try database.read { try StoredCoverage(of: relays, account: account, in: $0) }
  }
}

extension TransactionCoverage {
  public func storedCoverage(account: PublicKey, relays: [RelayURL]) throws -> StoredCoverage {
    try StoredCoverage(of: relays, account: account, in: db)
  }
}

/// The coverage tables inside a transaction the store already holds (`GRDBStore.evict(_:readingBack:)`): reads see
/// that transaction's writes, and no other write comes in between.
public struct TransactionCoverage: CoverageStore {
  let db: Database

  public func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) throws {
    try GRDBStore.recordFilterShape(shape, relay: relay, account: account, in: db)
  }

  public func filterShapes(relay: RelayURL, account: PublicKey) throws -> Set<FilterShape> {
    try GRDBStore.filterShapes(relay: relay, account: account, in: db)
  }

  public func recordCompleted(_ interval: CoverageInterval, account: PublicKey) throws {
    try GRDBStore.recordCompleted(interval, account: account, in: db)
  }

  public func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) throws
    -> [ClosedRange<Int64>]
  {
    try GRDBStore.completedIntervals(relay: relay, shape: shape, account: account, in: db)
  }

  public func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) throws {
    try GRDBStore.withdrawCompleted(interval, account: account, in: db)
  }

  public func cutCoverage(relay: RelayURL, account: PublicKey) throws -> CutCoverage? {
    try GRDBStore.cutCoverage(relay: relay, account: account, in: db)
  }
}
