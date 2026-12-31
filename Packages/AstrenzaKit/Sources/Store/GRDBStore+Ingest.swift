import GRDB
import NostrKit
import RelayCore
import StoreCore

/// What an ingest did with each event.
struct IngestReport: Hashable, Sendable {
  var inserted: [EventID] = []
  /// Already stored before this ingest (not verified again; only the relay was recorded), or an id that already
  /// verified earlier in the input.
  var duplicates: [EventID] = []
  /// Replaceable events that lost to a newer one of their key: stored ones replaced, or new ones not stored.
  var superseded: [EventID] = []
  /// Events whose id or signature did not verify: not stored, and their relay not recorded. A forged copy of an id that
  /// verified earlier in the input is a duplicate instead (it is not verified).
  var rejected: [EventID] = []
  /// Batches whose transaction failed and was rolled back: none of their events (and none of their relay records) were
  /// stored. Other batches are not affected.
  var failedBatches: [IngestFailure] = []
}

/// A batch whose write failed.
struct IngestFailure: Hashable, Sendable {
  /// The verified events of the batch, in input order.
  let ids: [EventID]
  let error: String
}

extension GRDBStore {
  /// Events per write transaction when the caller does not say.
  static let defaultBatchSize = 500

  /// Only tests take events in through here: what a relay sends goes through `IngestPipeline` and `insert`.
  ///
  /// Takes events as received from a relay and inserts the ones that verify, `batchSize` per transaction. An id
  /// already stored is a duplicate before any verification (its relay is recorded once); an id already verified in
  /// this call is a duplicate without being verified again (a valid event is verified once). Any other event is
  /// verified, so a forged copy ahead of the genuine event is rejected and cannot hide it. Synchronous and
  /// deterministic: same input and database, same report.
  ///
  /// - Parameter verify: how to verify one event. A `VerifiedEvent` comes only from `VerifiedEvent(verifying:)` or
  ///   from the proof of an event verified before (`VerifiedEvent(_:proof:)`), so a caller can count or observe
  ///   verification but not skip it.
  /// - Throws: when the duplicate lookup fails (nothing was written then). A failing batch write does not throw; it is
  ///   reported in `failedBatches`.
  func ingest(
    _ events: [Event], from relay: RelayURL?, batchSize: Int = defaultBatchSize,
    verify: (Event) -> VerifiedEvent? = { VerifiedEvent(verifying: $0) }
  ) throws -> IngestReport {
    var report = IngestReport()
    let stored = try storedIDs(Array(Set(events.map(\.id))))
    var known: [EventID] = []
    var knownSet: Set<EventID> = []
    var knownOccurrences: [EventID] = []
    var verifiedIDs: Set<EventID> = []
    var verified: [VerifiedEvent] = []
    for event in events {
      if stored.contains(event.id) {
        if knownSet.insert(event.id).inserted { known.append(event.id) }
        knownOccurrences.append(event.id)
      } else if verifiedIDs.contains(event.id) {
        report.duplicates.append(event.id)
      } else if let checked = verify(event) {
        verifiedIDs.insert(event.id)
        verified.append(checked)
      } else {
        report.rejected.append(event.id)
      }
    }
    if !known.isEmpty {
      // Recording the relay of a known event is its own small transaction.
      do {
        try database.write { db in try Self.recordSeen(known, relay: relay, in: db) }
        report.duplicates += knownOccurrences
      } catch {
        report.failedBatches.append(IngestFailure(ids: known, error: "\(error)"))
      }
    }
    let size = max(1, batchSize)
    for start in stride(from: 0, to: verified.count, by: size) {
      let batch = Array(verified[start..<min(start + size, verified.count)])
      do {
        let result = try database.write { try insert(batch, from: relay, in: $0) }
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
    try ids.isEmpty ? [] : database.read { try Self.storedIDs(ids, in: $0) }
  }

  static func storedIDs(_ ids: [EventID], in db: Database) throws -> Set<EventID> {
    let found = try String.fetchAll(
      db, sql: "SELECT id FROM event WHERE id IN (SELECT value FROM json_each(?))",
      arguments: [json(ids.map(\.hex))])
    return Set(found.compactMap(EventID.init(hex:)))
  }

  static func recordSeen(_ ids: [EventID], relay: RelayURL?, in db: Database) throws {
    guard let relay else { return }
    let statement = try db.cachedStatement(sql: "INSERT OR IGNORE INTO event_seen (event_id, relay) VALUES (?, ?)")
    for id in ids { try statement.execute(arguments: [id.hex, relay.string]) }
  }
}
