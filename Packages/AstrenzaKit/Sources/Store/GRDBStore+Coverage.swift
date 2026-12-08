import GRDB
import NostrKit
import RelayCore
import StoreCore

extension GRDBStore: CoverageStore {
  public func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) throws {
    let text = try Self.text(of: shape)
    try database.write { db in
      try db.execute(
        sql: "INSERT OR IGNORE INTO filter_shape (account, relay, shape) VALUES (?, ?, ?)",
        arguments: [account.hex, relay.string, text])
    }
  }

  public func filterShapes(relay: RelayURL, account: PublicKey) throws -> Set<FilterShape> {
    let texts = try database.read { db in
      try String.fetchAll(
        db, sql: "SELECT shape FROM filter_shape WHERE account = ? AND relay = ?",
        arguments: [account.hex, relay.string])
    }
    return Set(try texts.map(Self.shape))
  }

  /// Merges the interval with the stored ones of its account, relay and shape (overlapping and adjacent ones become
  /// one) in one transaction.
  public func recordCompleted(_ interval: CoverageInterval, account: PublicKey) throws {
    guard interval.since <= interval.until else { return }
    let key = CoverageKey(account: account.hex, relay: interval.relay.string, shape: try Self.text(of: interval.shape))
    try database.write { db in
      let ranges = try Self.ranges(key, in: db) + [interval.since...interval.until]
      try Self.replaceRanges(key, with: ClosedRange.merged(ranges), in: db)
    }
  }

  public func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) throws
    -> [ClosedRange<Int64>]
  {
    let key = CoverageKey(account: account.hex, relay: relay.string, shape: try Self.text(of: shape))
    return try database.read { try Self.ranges(key, in: $0) }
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
