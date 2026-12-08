import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import Store

struct IngestTests {
  static let author = TestSigner(label: "grdb-ingest-author")
  static let relay = RelayURL("wss://ingest.example")
  static let otherRelay = RelayURL("wss://ingest-other.example")

  static func notes(_ count: Int, from second: Int64 = 100) -> [Event] {
    (0..<count).map { author.sign(createdAt: second + Int64($0), kind: 1, content: "ingest \($0)") }
  }

  /// The same id with other content: the id no longer matches, so it does not verify.
  static func forged(_ event: Event) -> Event {
    Event(
      id: event.id, pubkey: event.pubkey, createdAt: event.createdAt, kind: event.kind, tags: event.tags,
      content: event.content + " forged", sig: event.sig)
  }

  @Test func storedEventsAreNotVerifiedAgain() throws {
    let store = try GRDBStore()
    let events = Self.notes(5)
    var first = 0
    let initial = try store.ingest(Array(events[0..<3]), from: Self.relay) {
      first += 1
      return VerifiedEvent(verifying: $0)
    }
    #expect(first == 3 && initial.inserted == events[0..<3].map(\.id))
    var verified: [EventID] = []
    // Two stored, two new, one new repeated in the input.
    let input = [events[0], events[3], events[1], events[4], events[3]]
    let report = try store.ingest(input, from: Self.otherRelay) {
      verified.append($0.id)
      return VerifiedEvent(verifying: $0)
    }
    #expect(verified == [events[3].id, events[4].id], "only the new events are verified, once each")
    #expect(report.inserted == [events[3].id, events[4].id])
    #expect(Set(report.duplicates) == [events[0].id, events[1].id, events[3].id] && report.duplicates.count == 3)
    #expect(report.rejected.isEmpty && report.superseded.isEmpty && report.failedBatches.isEmpty)
    #expect(try store.relays(seen: events[0].id) == [Self.relay, Self.otherRelay], "the relay of a duplicate is kept")
  }

  @Test func eventsThatDoNotVerifyAreRejected() throws {
    let store = try GRDBStore()
    let events = Self.notes(3)
    let report = try store.ingest([events[0], Self.forged(events[1]), events[2]], from: Self.relay)
    #expect(report.inserted == [events[0].id, events[2].id])
    #expect(report.rejected == [events[1].id])
    #expect(try store.event(id: events[1].id) == nil)
    #expect(try store.relays(seen: events[1].id).isEmpty, "a rejected event's relay is not recorded")
  }

  /// Dedupe runs on ids before verification: a forged copy of a stored id counts as a duplicate, and the stored event
  /// stays as it was.
  @Test func aForgedCopyOfAStoredIDIsADuplicate() throws {
    let store = try GRDBStore()
    let event = Self.notes(1)[0]
    _ = try store.ingest([event], from: Self.relay)
    let report = try store.ingest([Self.forged(event)], from: Self.otherRelay)
    #expect(report.duplicates == [event.id] && report.rejected.isEmpty)
    #expect(try store.event(id: event.id) == event)
  }

  /// A forged copy ahead of the genuine event in one call does not hide it: the copy is rejected, the genuine event is
  /// verified and stored, and its relay is recorded.
  @Test func aForgedCopyAheadOfTheGenuineEventIsRejected() throws {
    let store = try GRDBStore()
    let event = Self.notes(1)[0]
    var verified = 0
    let report = try store.ingest([Self.forged(event), event], from: Self.relay) {
      verified += 1
      return VerifiedEvent(verifying: $0)
    }
    #expect(report.rejected == [event.id] && report.inserted == [event.id] && report.duplicates.isEmpty)
    #expect(verified == 2)
    #expect(try store.event(id: event.id) == event)
    #expect(try store.relays(seen: event.id) == [Self.relay])
  }

  /// Once an id verified in this call, a later copy with that id is a duplicate without being verified (a forged copy
  /// included): the stored event is the verified one.
  @Test func aCopyAfterTheGenuineEventIsADuplicateWithoutVerifying() throws {
    let store = try GRDBStore()
    let event = Self.notes(1)[0]
    var verified = 0
    let report = try store.ingest([event, Self.forged(event), event], from: Self.relay) {
      verified += 1
      return VerifiedEvent(verifying: $0)
    }
    #expect(report.inserted == [event.id] && report.duplicates == [event.id, event.id] && report.rejected.isEmpty)
    #expect(verified == 1, "a valid event is verified once")
    #expect(try store.event(id: event.id) == event)
  }

  @Test func replaceableEventsReportSuperseded() throws {
    let store = try GRDBStore()
    let old = Self.author.sign(createdAt: 100, kind: 0, content: "{}")
    let new = Self.author.sign(createdAt: 200, kind: 0, content: "{\"name\":\"n\"}")
    let report = try store.ingest([old, new], from: Self.relay, batchSize: 1)
    #expect(report.inserted == [old.id, new.id] && report.superseded == [old.id])
    let stale = try store.ingest([old], from: Self.relay)
    #expect(stale.superseded == [old.id] && stale.inserted.isEmpty)
  }

  @Test func batchesAreSplitByTheBatchSize() throws {
    let store = try GRDBStore()
    let events = Self.notes(7)
    var transactions = 0
    store.database.add(transactionObserver: CommitCounter { transactions += 1 }, extent: .databaseLifetime)
    let report = try store.ingest(events, from: Self.relay, batchSize: 3)
    #expect(report.inserted == events.map(\.id))
    #expect(transactions == 3, "7 events in batches of 3")
  }

  /// A write that fails rolls back its whole batch (events, tags, relay records) and is reported; the batches before
  /// and after it are stored.
  @Test func aFailingBatchIsRolledBackAndReported() throws {
    let store = try GRDBStore()
    let events = Self.notes(6)
    let failing = events[3]
    try store.database.write { db in
      try db.execute(
        sql: """
          CREATE TEMP TRIGGER fail_one BEFORE INSERT ON event WHEN NEW.id = '\(failing.id.hex)'
          BEGIN SELECT RAISE(ABORT, 'synthetic write failure'); END
          """)
    }
    let report = try store.ingest(events, from: Self.relay, batchSize: 2)
    #expect(report.inserted == [events[0], events[1], events[4], events[5]].map(\.id))
    #expect(report.failedBatches.map(\.ids) == [[events[2].id, events[3].id]])
    #expect(report.failedBatches.first?.error.contains("synthetic write failure") == true)
    #expect(try store.event(id: events[2].id) == nil, "the other event of the failed batch is rolled back")
    #expect(try store.relays(seen: events[2].id).isEmpty, "and so is its relay record")
    #expect(try store.events(matching: Filter(kinds: [1])).count == 4)
    // Once the fault is gone, ingesting again stores the rest; the stored ones are duplicates.
    try store.database.write { try $0.execute(sql: "DROP TRIGGER fail_one") }
    let again = try store.ingest(events, from: Self.relay, batchSize: 2)
    #expect(again.inserted == [events[2].id, events[3].id] && again.duplicates.count == 4)
  }

  @Test func theSameInputGivesTheSameReport() throws {
    let events = Self.notes(4) + [Self.forged(Self.notes(1, from: 900)[0])] + Self.notes(2)
    let first = try GRDBStore().ingest(events, from: Self.relay, batchSize: 2)
    let second = try GRDBStore().ingest(events, from: Self.relay, batchSize: 2)
    #expect(first == second)
    #expect(first.inserted.count == 4 && first.duplicates.count == 2 && first.rejected.count == 1)
  }
}

/// Counts committed transactions.
private final class CommitCounter: TransactionObserver, @unchecked Sendable {
  let committed: () -> Void

  init(_ committed: @escaping () -> Void) {
    self.committed = committed
  }

  func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
  func databaseDidChange(with event: DatabaseEvent) {}
  func databaseDidCommit(_ db: Database) { committed() }
  func databaseDidRollback(_ db: Database) {}
}
