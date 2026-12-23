import GRDB
import NostrKit
import RelayCore
import StoreCore

/// A stored deletion request (kind 5, NIP-09) naming a target. The store keeps them forever and applies none: the
/// materializer checks the NIP-09 rules (the request's author must be the target's author; a coordinate deletion
/// covers versions up to the request's `created_at`).
public struct DeletionRequest: Hashable, Sendable {
  /// The kind 5 event.
  public let id: EventID
  public let author: PublicKey
  public let createdAt: Int64
}

extension GRDBStore {
  /// Deletion requests with an `e` tag naming the event, newest first.
  public func deletionRequests(targeting id: EventID) throws -> [DeletionRequest] {
    try deletionRequests(where: "deletion_target.target_id = ?", id.hex)
  }

  /// Deletion requests with an `a` tag naming the coordinate, newest first.
  public func deletionRequests(targeting coordinate: EventCoordinate) throws -> [DeletionRequest] {
    try deletionRequests(where: "deletion_target.target_coordinate = ?", coordinate.description)
  }

  private func deletionRequests(where condition: String, _ target: String) throws -> [DeletionRequest] {
    let rows = try database.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT DISTINCT event.id, event.pubkey, event.created_at FROM deletion_target
          JOIN event ON event.seq = deletion_target.event_seq
          WHERE \(condition) ORDER BY event.created_at DESC, event.id ASC
          """, arguments: [target])
    }
    return try rows.map { row in
      guard let author = PublicKey(hex: row["pubkey"]) else { throw GRDBStoreError.undecodable("pubkey") }
      return DeletionRequest(id: try Self.eventID(row["id"]), author: author, createdAt: row["created_at"])
    }
  }
}

/// Which events a retention pass evicts: those created before `before`, except deletion requests (kind 5, kept
/// forever), events by the accounts on this device, events still in the outbox, and whatever the pass keeps by author,
/// kind or id (plan 5.3: followed authors get a longer window, so a caller runs one pass per window).
public struct RetentionPolicy: Hashable, Sendable {
  /// Events with `created_at` below this second may be evicted.
  public var before: Int64
  /// The accounts on this device: their own events are never evicted.
  public var accounts: Set<PublicKey>
  /// Authors this pass keeps (for example the followed authors in the short window).
  public var keptAuthors: Set<PublicKey>
  /// Kinds this pass keeps, besides kind 5.
  public var keptKinds: Set<Int>
  /// Events this pass keeps whatever their age (for example those referenced by visible rows).
  public var keptEvents: Set<EventID>

  public init(
    before: Int64, accounts: Set<PublicKey>, keptAuthors: Set<PublicKey> = [], keptKinds: Set<Int> = [],
    keptEvents: Set<EventID> = []
  ) {
    self.before = before
    self.accounts = accounts
    self.keptAuthors = keptAuthors
    self.keptKinds = keptKinds
    self.keptEvents = keptEvents
  }
}

/// What a retention pass did.
public struct RetentionReport: Hashable, Sendable {
  /// Evicted events, newest first.
  public var evicted: [EventID] = []
  /// Coverage entries (account, relay, shape) whose intervals shrank.
  public var shrunkCoverage = 0
  /// Stored coverage shapes (their filter JSON) that did not decode. Their coverage was cut as if they matched every
  /// evicted event, since the pass cannot tell.
  public var undecodableShapes: [String] = []
}

extension GRDBStore {
  /// Evicts the events the policy selects and shrinks coverage to match, in one transaction: for every account, relay
  /// and shape whose filter matches an evicted event, the completed intervals are cut to the seconds after the newest
  /// evicted match. Coverage then never claims a range the store no longer holds, and what stays is the newer side
  /// that a timeline reads first. Their relay records go with the events; deletion requests stay, also when their
  /// targets go.
  public func evict(_ policy: RetentionPolicy) throws -> RetentionReport {
    try database.write { try Self.evict(policy, in: $0) }
  }

  /// `evict(_:)`, then `readBack` in the same transaction: it reads the coverage as the eviction left it, before any
  /// other write, and the eviction commits only with it (an error it throws rolls the eviction back).
  public func evict<Value>(
    _ policy: RetentionPolicy, readingBack readBack: (TransactionCoverage) throws -> Value
  ) throws -> (RetentionReport, Value) {
    try database.write { db in
      let report = try Self.evict(policy, in: db)
      return (report, try readBack(TransactionCoverage(db: db)))
    }
  }

  private static func evict(_ policy: RetentionPolicy, in db: Database) throws -> RetentionReport {
    try db.execute(sql: "DROP TABLE IF EXISTS temp.evicting")
    try db.execute(
      sql: """
        CREATE TEMP TABLE evicting AS SELECT seq, id, created_at FROM event
        WHERE created_at < ? AND kind != 5
          AND pubkey NOT IN (SELECT value FROM json_each(?))
          AND kind NOT IN (SELECT value FROM json_each(?))
          AND id NOT IN (SELECT value FROM json_each(?))
          AND id NOT IN (SELECT event_id FROM outbox)
        """,
      arguments: [
        policy.before, Self.json(policy.accounts.union(policy.keptAuthors).map(\.hex)),
        "[" + policy.keptKinds.map(String.init).joined(separator: ",") + "]", Self.json(policy.keptEvents.map(\.hex)),
      ])
    var report = RetentionReport()
    report.evicted = try String.fetchAll(db, sql: "SELECT id FROM temp.evicting ORDER BY created_at DESC, id ASC")
      .map(Self.eventID)
    if !report.evicted.isEmpty {
      try shrinkCoverage(&report, in: db)
      try db.execute(sql: "DELETE FROM event_seen WHERE event_id IN (SELECT id FROM temp.evicting)")
      try db.execute(sql: "DELETE FROM event WHERE seq IN (SELECT seq FROM temp.evicting)")
    }
    try db.execute(sql: "DROP TABLE temp.evicting")
    return report
  }

  /// Cuts the coverage of every shape that matches an event in `temp.evicting`, counting the entries that changed. A
  /// stored shape that does not decode is reported and cut as if it matched every evicted event: the pass cannot tell,
  /// and coverage must never claim an evicted event.
  private static func shrinkCoverage(_ report: inout RetentionReport, in db: Database) throws {
    var newestEvicted: [String: Int64?] = [:]
    let keys = try Row.fetchAll(db, sql: "SELECT DISTINCT account, relay, shape FROM coverage").map { row in
      CoverageKey(account: row["account"], relay: row["relay"], shape: row["shape"])
    }
    for key in keys {
      let newest: Int64?
      if let cached = newestEvicted[key.shape] {
        newest = cached
      } else {
        var whereClause = "1"
        var arguments = StatementArguments()
        if let condition = try? FilterSQL(try Self.shape(key.shape).filter) {
          whereClause = condition.whereClause
          arguments = condition.arguments
        } else {
          report.undecodableShapes.append(key.shape)
        }
        newest = try Int64.fetchOne(
          db,
          sql: """
            SELECT MAX(event.created_at) FROM event
            WHERE event.seq IN (SELECT seq FROM temp.evicting) AND \(whereClause)
            """, arguments: arguments)
        newestEvicted[key.shape] = newest
      }
      guard let newest else { continue }
      let ranges = try Self.ranges(key, in: db)
      let kept = ranges.compactMap { range in
        range.upperBound <= newest ? nil : Swift.max(range.lowerBound, newest + 1)...range.upperBound
      }
      guard kept != ranges else { continue }
      try Self.replaceRanges(key, with: kept, in: db)
      report.shrunkCoverage += 1
    }
    report.undecodableShapes.sort()
  }

  /// The compaction sweep (decision 0002, M2b-5/M2b-6b store line): removes the relay records (`event_seen`) of events
  /// the store does not hold, that is of replaceable events that lost to a newer one of their key (when they arrived,
  /// or later when a newer one replaced them). An insert records the relay and stores the event in one transaction, and
  /// eviction removes the records of what it evicts, so these are the only rows the sweep finds. Returns how many rows
  /// it removed. The sync shell runs it in the retention slot, serialized with paging and ingest.
  ///
  /// The work is bounded: one call removes at most `limit` rows in one short transaction, and the next call (the next
  /// retention slot) goes on where it stopped.
  @discardableResult
  public func compactSeenRecords(limit: Int = compactionLimit) throws -> Int {
    try database.write { db in
      try db.execute(
        sql: """
          DELETE FROM event_seen WHERE (event_id, relay) IN (
            SELECT event_id, relay FROM event_seen WHERE event_id NOT IN (SELECT id FROM event) LIMIT ?)
          """,
        arguments: [max(0, limit)])
      return db.changesCount
    }
  }

  /// The most relay records one compaction sweep removes.
  public static let compactionLimit = 10_000
  /// The most relay records one bounded sweep looks at (`sweepSeenRecords`).
  public static let compactionScanLimit = 50_000

  /// Where a bounded sweep stopped: the last relay record it looked at, in key order.
  public struct SeenRecordKey: Hashable, Sendable {
    public let eventID: String
    public let relay: String
  }

  /// What one bounded sweep did, and where the next one goes on (nil: from the start, the table was looked at to its
  /// end).
  public struct SeenSweep: Hashable, Sendable {
    public let removed: Int
    public let next: SeenRecordKey?
  }

  /// The compaction sweep with its scan bounded as well: it looks at no more than `scanLimit` relay records in key
  /// order after `after` (from the start when nil) and removes at most `limit` of them, those of events the store does
  /// not hold, in one short transaction. The returned key is where the next sweep goes on; repeated sweeps pass over the
  /// whole table and start again. The rules are `compactSeenRecords`'s: only records of events not stored go.
  public func sweepSeenRecords(
    after: SeenRecordKey?, limit: Int = compactionLimit, scanLimit: Int = compactionScanLimit
  ) throws -> SeenSweep {
    try database.write { db in
      let rows: [Row]
      if let after {
        rows = try Row.fetchAll(
          db, sql: Self.sweepAfterSQL, arguments: [after.eventID, after.relay, max(1, scanLimit)])
      } else {
        rows = try Row.fetchAll(db, sql: Self.sweepFromStartSQL, arguments: [max(1, scanLimit)])
      }
      var orphans: [SeenRecordKey] = []
      var last: SeenRecordKey?
      var stoppedEarly = false
      for row in rows {
        let key = SeenRecordKey(eventID: row["event_id"], relay: row["relay"])
        if row["orphan"] as Bool {
          guard orphans.count < max(0, limit) else {
            stoppedEarly = true
            break
          }
          orphans.append(key)
        }
        last = key
      }
      let statement = try db.cachedStatement(sql: "DELETE FROM event_seen WHERE event_id = ? AND relay = ?")
      for key in orphans { try statement.execute(arguments: [key.eventID, key.relay]) }
      // A scan that reached the end of the table, without stopping at the removal limit, starts over next time.
      let next = rows.count < max(1, scanLimit) && !stoppedEarly ? nil : last
      return SeenSweep(removed: orphans.count, next: next)
    }
  }

  /// The sweep's scan from the start of the table, in key order.
  static let sweepFromStartSQL = """
    SELECT s.event_id, s.relay, e.id IS NULL AS orphan FROM event_seen s LEFT JOIN event e ON e.id = s.event_id
    ORDER BY s.event_id, s.relay LIMIT ?
    """

  /// The sweep's scan after a cursor. A plain row-value comparison, so SQLite seeks in the primary key instead of
  /// walking every row before the cursor (an `? IS NULL OR …` form scans the table from its start).
  static let sweepAfterSQL = """
    SELECT s.event_id, s.relay, e.id IS NULL AS orphan FROM event_seen s LEFT JOIN event e ON e.id = s.event_id
    WHERE (s.event_id, s.relay) > (?, ?) ORDER BY s.event_id, s.relay LIMIT ?
    """

  static func json(_ hex: [String]) -> String {
    "[" + hex.sorted().map { "\"\($0)\"" }.joined(separator: ",") + "]"
  }
}
