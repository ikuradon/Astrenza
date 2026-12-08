import GRDB
import NostrKit
import RelayCore
import StoreCore

/// What an ingest did with each event.
public struct IngestReport: Hashable, Sendable {
  public var inserted: [EventID] = []
  /// Already stored before this ingest (not verified again; only the relay was recorded), or repeated in the input.
  public var duplicates: [EventID] = []
  /// Replaceable events that lost to a newer one of their key: stored ones replaced, or new ones not stored.
  public var superseded: [EventID] = []
  /// Events whose id or signature did not verify: not stored, and their relay not recorded.
  public var rejected: [EventID] = []
  /// Batches whose transaction failed and was rolled back: none of their events (and none of their relay records) were
  /// stored. Other batches are not affected.
  public var failedBatches: [IngestFailure] = []

  public init() {}
}

/// A batch whose write failed.
public struct IngestFailure: Hashable, Sendable {
  /// The verified events of the batch, in input order.
  public let ids: [EventID]
  public let error: String
}

extension GRDBStore {
  /// Events per write transaction when the caller does not say.
  public static let defaultBatchSize = 500

  /// Takes events as received from a relay: drops the ones already stored (and repeats within the input) before
  /// verifying, verifies the rest, and inserts the verified ones `batchSize` per transaction. Synchronous and
  /// deterministic: same input and database, same report.
  ///
  /// - Parameter verify: how to verify one event; only `VerifiedEvent(verifying:)` can make a `VerifiedEvent`, so a
  ///   caller can count or observe verification but not skip it.
  /// - Throws: when the duplicate lookup fails (nothing was written then). A failing batch write does not throw; it is
  ///   reported in `failedBatches`.
  public func ingest(
    _ events: [Event], from relay: RelayURL?, batchSize: Int = defaultBatchSize,
    verify: (Event) -> VerifiedEvent? = { VerifiedEvent(verifying: $0) }
  ) throws -> IngestReport {
    var report = IngestReport()
    var unique: [Event] = []
    var seenInInput: Set<EventID> = []
    for event in events {
      if seenInInput.insert(event.id).inserted { unique.append(event) } else { report.duplicates.append(event.id) }
    }
    let stored = try storedIDs(unique.map(\.id))
    let known = unique.filter { stored.contains($0.id) }
    if !known.isEmpty {
      // Recording the relay of a known event is its own small transaction.
      do {
        try database.write { db in try Self.recordSeen(known.map(\.id), relay: relay, in: db) }
        report.duplicates += known.map(\.id)
      } catch {
        report.failedBatches.append(IngestFailure(ids: known.map(\.id), error: "\(error)"))
      }
    }
    var verified: [VerifiedEvent] = []
    for event in unique where !stored.contains(event.id) {
      if let checked = verify(event) { verified.append(checked) } else { report.rejected.append(event.id) }
    }
    let size = max(1, batchSize)
    for start in stride(from: 0, to: verified.count, by: size) {
      let batch = Array(verified[start..<min(start + size, verified.count)])
      do {
        let result = try database.write { try Self.insert(batch, from: relay, in: $0) }
        report.inserted += result.inserted
        report.duplicates += result.duplicates
        report.superseded += result.superseded
      } catch {
        report.failedBatches.append(IngestFailure(ids: batch.map(\.id), error: "\(error)"))
      }
    }
    return report
  }

  /// The ids among `ids` that are stored.
  func storedIDs(_ ids: [EventID]) throws -> Set<EventID> {
    guard !ids.isEmpty else { return [] }
    let json = "[" + ids.map { "\"\($0.hex)\"" }.joined(separator: ",") + "]"
    let found = try database.read { db in
      try String.fetchAll(
        db, sql: "SELECT id FROM event WHERE id IN (SELECT value FROM json_each(?))", arguments: [json])
    }
    return Set(found.compactMap(EventID.init(hex:)))
  }

  static func recordSeen(_ ids: [EventID], relay: RelayURL?, in db: Database) throws {
    guard let relay else { return }
    let statement = try db.cachedStatement(sql: "INSERT OR IGNORE INTO event_seen (event_id, relay) VALUES (?, ?)")
    for id in ids { try statement.execute(arguments: [id.hex, relay.string]) }
  }
}
