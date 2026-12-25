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

extension GRDBStore {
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
