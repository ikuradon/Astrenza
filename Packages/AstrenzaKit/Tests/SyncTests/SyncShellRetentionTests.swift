import AstrenzaCore
import FakeRelay
import Foundation
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import StoreCore
import Synchronization
import Testing

@testable import Store
@testable import Sync
@testable import SyncCore

/// The sync shell's retention slot on fake relays and an in-memory GRDB store: eviction, the `event_seen` sweep and the
/// coverage read back (decision 0002, M2b-5b shell rules).
@Suite(.serialized, .hangCap)
struct SyncShellRetentionTests {
  typealias Fix = SyncFixtures

  @Test func retentionRunsOnlyAfterPagingEndsAndSweepsInItsSlot() async throws {
    let store = try GRDBStore()
    let stranger = TestSigner(label: "shell-stranger")
    let old = stranger.sign(createdAt: Fix.now - 30 * 86_400, kind: 1, content: "old")
    let superseded = stranger.sign(createdAt: Fix.now - 20, kind: 0, content: "{}")
    let newer = stranger.sign(createdAt: Fix.now - 10, kind: 0, content: "{}")
    for event in [old, superseded, newer] {
      _ = try store.ingest([event], from: Fix.relayB)
    }
    #expect(try store.relays(seen: superseded.id) == [Fix.relayB])
    var bed = try SyncWorld.make(configure: [Fix.relayA: { $0.neverAnswer = true }])
    bed = try SyncTestBed(
      account: Fix.account.publicKey, relays: bed.network.state.withLock { Array($0.relays.values) },
      nip05: bed.nip05.answers.withLock { $0 }, store: store)
    await bed.discoverAndStart()
    #expect(await bed.sync.machine?.ranges.isEmpty == false, "relay A's resume pages")
    await bed.sync.requestRetention(RetentionPolicy(before: Fix.now - 7 * 86_400, accounts: [Fix.account.publicKey]))
    await bed.settle()
    #expect(try store.event(id: old.id) != nil, "retention waits while a range pages")
    #expect(!(await bed.state.notes.contains { if case .retention = $0 { true } else { false } }))
    await bed.advance(by: .seconds(31))
    #expect(await bed.sync.machine?.ranges.isEmpty == true)
    #expect(try store.event(id: old.id) == nil, "evicted once paging ended")
    #expect(try store.relays(seen: superseded.id).isEmpty, "the sweep ran in the slot")
    #expect(try store.relays(seen: newer.id) == [Fix.relayB])
    #expect(await bed.state.notes.contains(.retention(evicted: 1, shrunkCoverage: 0, sweptRelayRecords: 1)))
  }

  /// The account's own notes, reposts, reactions and deletions stay, also under a policy that does not name it: Home and
  /// the action buttons show them from the store alone.
  @Test func theAccountsOwnEventsAreNeverEvicted() async throws {
    let old = Fix.now - 30 * 86_400
    let other = Fix.authors[0].sign(createdAt: old, kind: 1, content: "old")
    let own = [1, 5, 6, 7, 16].map {
      Fix.account.sign(createdAt: old, kind: $0, tags: [["e", other.id.hex]], content: "")
    }
    let bed = try SyncWorld.make()
    _ = try bed.store.ingest([other] + own, from: nil)
    await bed.discoverAndStart()
    await bed.sync.requestRetention(RetentionPolicy(before: Fix.now - 86_400, accounts: []))
    await bed.settle()
    #expect(try bed.store.event(id: other.id) == nil)
    #expect(try own.allSatisfy { try bed.store.event(id: $0.id) != nil })
  }

  @Test func anUndecodableCoverageShapeIsListedInTheNotes() async throws {
    let bed = try SyncWorld.make()
    let stranger = TestSigner(label: "shell-stranger")
    _ = try bed.store.ingest([stranger.sign(createdAt: Fix.now - 30 * 86_400, kind: 1, content: "old")], from: nil)
    try await bed.store.database.write { db in
      try db.execute(
        sql: "INSERT INTO coverage (account, relay, shape, since, until) VALUES (?, ?, 'not a shape', 0, 10)",
        arguments: [Fix.account.publicKey.hex, Fix.relayA.string])
    }
    await bed.discoverAndStart()
    await bed.sync.requestRetention(RetentionPolicy(before: Fix.now - 86_400, accounts: [Fix.account.publicKey]))
    await bed.settle()
    #expect(await bed.state.notes.contains(.undecodableCoverageShape("not a shape")))
  }

  /// An old note of author 0, stored, and relay A's coverage over it after the home sync (its window is the last hour).
  private static func coveredOldNote(_ bed: SyncTestBed) throws -> Event {
    let old = Fix.authors[0].sign(createdAt: Fix.now - 2000, kind: 1, content: "shell old")
    _ = try bed.store.ingest([old], from: nil)
    return old
  }

  private static func insertUndecodableCoverage(_ bed: SyncTestBed) async throws {
    try await bed.store.database.write { db in
      try db.execute(
        sql: "INSERT INTO coverage (account, relay, shape, since, until) VALUES (?, ?, 'not a coverage shape', 0, 10)",
        arguments: [Fix.account.publicKey.hex, Fix.relayA.string])
    }
  }

  /// Relay B's coverage cannot be read back after eviction (a stored filter shape does not decode). Relay A's coverage
  /// is read back as eviction left it and relay B gets none: the machine never keeps the coverage from before the
  /// eviction, which claims the evicted note. The eviction's undecodable coverage shape is still noted.
  @Test func aRelayWhoseCoverageCannotBeReadBackGetsNoneAfterRetention() async throws {
    let bed = try SyncWorld.twoRelays(budget: 5)
    let old = try Self.coveredOldNote(bed)
    try await Self.insertUndecodableCoverage(bed)
    try await bed.store.database.write { db in
      try db.execute(
        sql: "INSERT INTO filter_shape (account, relay, shape) VALUES (?, ?, 'not a shape')",
        arguments: [Fix.account.publicKey.hex, Fix.relayB.string])
    }
    await bed.discoverAndStart()
    let author = Fix.authors[0].publicKey
    let before = try #require(await bed.sync.machine?.coverage)
    #expect(before.covered(author, on: Fix.relayA).contains { $0.contains(old.createdAt) })
    await bed.sync.requestRetention(RetentionPolicy(before: Fix.now - 1000, accounts: [Fix.account.publicKey]))
    await bed.settle()
    #expect(try bed.store.event(id: old.id) == nil)
    let after = try #require(await bed.sync.machine?.coverage)
    let stored = try CoverageSnapshot.load(
      from: bed.store, account: Fix.account.publicKey, relays: [Fix.relayA], kinds: SyncConfig().kinds)
    #expect(after.covered(author, on: Fix.relayA) == stored.covered(author, on: Fix.relayA))
    #expect(!after.covered(author, on: Fix.relayA).contains { $0.contains(old.createdAt) })
    #expect(after.covered(author, on: Fix.relayB).isEmpty, "an unreadable relay gets no coverage")
    let notes = await bed.state.notes
    #expect(notes.contains(.undecodableCoverageShape("not a coverage shape")))
    #expect(notes.contains { if case .retention = $0 { true } else { false } })
    #expect(!notes.contains { if case .retentionFailed = $0 { true } else { false } })
    let unreadable = notes.filter { note in
      if case .coverageStoreFailed(let text) = note { text.hasPrefix(Fix.relayB.string) } else { false }
    }
    #expect(unreadable.count == 2, "at start and at the read back: \(notes)")
  }

  /// The `event_seen` sweep fails after eviction committed: the failure is noted, and the machine still gets the
  /// coverage eviction left and the eviction's undecodable shapes.
  @Test func aFailingSweepStillHandsTheMachineTheCoverageEvictionLeft() async throws {
    let bed = try SyncWorld.twoRelays(budget: 5)
    let old = try Self.coveredOldNote(bed)
    try await Self.insertUndecodableCoverage(bed)
    // A superseded profile leaves a relay record for the sweep.
    let stranger = TestSigner(label: "shell-stranger")
    let superseded = stranger.sign(createdAt: Fix.now - 20, kind: 0, content: "{}")
    _ = try bed.store.ingest([superseded], from: Fix.relayB)
    _ = try bed.store.ingest([stranger.sign(createdAt: Fix.now - 10, kind: 0, content: "{}")], from: Fix.relayB)
    await bed.discoverAndStart()
    let author = Fix.authors[0].publicKey
    #expect(
      await bed.sync.machine?.coverage.covered(author, on: Fix.relayA).contains { $0.contains(old.createdAt) } == true)
    try await bed.store.database.write { db in
      try db.execute(
        sql: "CREATE TEMP TRIGGER refuse_sweep BEFORE DELETE ON event_seen BEGIN SELECT RAISE(FAIL, 'refused'); END")
    }
    // Relay lists are kept, so eviction deletes no relay record and only the sweep meets the trigger.
    await bed.sync.requestRetention(
      RetentionPolicy(before: Fix.now - 1000, accounts: [Fix.account.publicKey], keptKinds: [10_002]))
    await bed.settle()
    #expect(try bed.store.event(id: old.id) == nil, "eviction committed")
    #expect(try bed.store.relays(seen: superseded.id) == [Fix.relayB], "the sweep failed")
    let after = try #require(await bed.sync.machine?.coverage)
    #expect(!after.covered(author, on: Fix.relayA).contains { $0.contains(old.createdAt) })
    #expect(!after.covered(author, on: Fix.relayA).isEmpty)
    let notes = await bed.state.notes
    #expect(notes.contains(.undecodableCoverageShape("not a coverage shape")))
    #expect(notes.contains { if case .retentionFailed = $0 { true } else { false } })
  }

  /// The sweep of one retention slot is bounded; the next slot goes on where it stopped.
  @Test func eachRetentionSlotSweepsAtMostItsLimit() async throws {
    let bed = try SyncWorld.make()
    for index in 0..<3 {
      let stranger = TestSigner(label: "shell-sweep-\(index)")
      _ = try bed.store.ingest([stranger.sign(createdAt: Fix.now - 20, kind: 0, content: "{}")], from: Fix.relayB)
      _ = try bed.store.ingest([stranger.sign(createdAt: Fix.now - 10, kind: 0, content: "{}")], from: Fix.relayB)
    }
    await bed.sync.writer.setSweepLimit(2)
    await bed.discoverAndStart()
    let policy = RetentionPolicy(before: Fix.now - 30 * 86_400, accounts: [Fix.account.publicKey])
    var swept: [Int] = []
    for _ in 0..<3 {
      await bed.sync.requestRetention(policy)
      await bed.settle()
      let last = await bed.state.notes.last { if case .retention = $0 { true } else { false } }
      if case .retention(_, _, let count) = last { swept.append(count) }
    }
    #expect(swept == [2, 1, 0])
  }

  /// Retention waits for paging; the last range's end records its coverage and opens the slot in one input. The
  /// coverage writes still queued then are taken before the eviction, so they never land over the read back and claim
  /// the evicted note.
  @Test func coverageRecordedJustBeforeTheSlotDoesNotOutliveTheEviction() async throws {
    let bed = try SyncWorld.twoRelays(budget: 5, neverAnswer: true)
    let old = try Self.coveredOldNote(bed)
    await bed.discoverAndStart()
    #expect(await bed.sync.machine?.ranges.count == 2)
    await bed.sync.requestRetention(RetentionPolicy(before: Fix.now - 1000, accounts: [Fix.account.publicKey]))
    #expect(try bed.store.event(id: old.id) != nil, "retention waits while ranges page")
    let eose = RequestOutcome(ends: [.eose(hints: nil)])
    for _ in 0..<10 {
      guard let ranges = await bed.sync.machine?.ranges.values, !ranges.isEmpty else { break }
      let ends = ranges.flatMap { range in
        range.outstanding.keys.map {
          PoolEvent.finished(SessionKey(relay: range.relay, account: Fix.account.publicKey), $0, eose)
        }
      }
      await bed.sync.enqueue(.pool(ends))
    }
    #expect(try bed.store.event(id: old.id) == nil, "evicted once paging ended")
    let coverage = try #require(await bed.sync.machine?.coverage)
    let author = Fix.authors[0].publicKey
    for relay in [Fix.relayA, Fix.relayB] {
      #expect(!coverage.covered(author, on: relay).isEmpty)
      #expect(!coverage.covered(author, on: relay).contains { $0.contains(old.createdAt) }, "\(relay)")
    }
  }

  /// The gate's checkpoint: once eviction committed, the machine holds the coverage eviction left, already while the
  /// sweep runs (held here), not the coverage from before.
  @Test func theMachineHasThePostEvictionCoverageWhileTheSweepRuns() async throws {
    let bed = try SyncWorld.twoRelays(budget: 5)
    let old = try Self.coveredOldNote(bed)
    await bed.discoverAndStart()
    let author = Fix.authors[0].publicKey
    #expect(
      await bed.sync.machine?.coverage.covered(author, on: Fix.relayA).contains { $0.contains(old.createdAt) } == true)
    let gate = SweepGate()
    await bed.sync.writer.holdSweeps { await gate.hold() }
    let policy = RetentionPolicy(before: Fix.now - 1000, accounts: [Fix.account.publicKey])
    let retention = Task { await bed.sync.requestRetention(policy) }
    guard await spin(until: { await gate.holding > 0 }) else { return }
    #expect(try bed.store.event(id: old.id) == nil, "eviction committed")
    let during = try #require(await bed.sync.machine?.coverage)
    let stored = try CoverageSnapshot.load(
      from: bed.store, account: Fix.account.publicKey, relays: [Fix.relayA], kinds: SyncConfig().kinds)
    #expect(!during.covered(author, on: Fix.relayA).contains { $0.contains(old.createdAt) })
    #expect(during.covered(author, on: Fix.relayA) == stored.covered(author, on: Fix.relayA))
    await gate.release()
    await retention.value
    await bed.settle()
    #expect(await bed.state.notes.contains { if case .retention = $0 { true } else { false } })
  }
}

/// Holds every sweep until released.
actor SweepGate {
  private var held: [CheckedContinuation<Void, Never>] = []
  private var open = false

  var holding: Int { held.count }

  func hold() async {
    guard !open else { return }
    await withCheckedContinuation { held.append($0) }
  }

  func release() {
    open = true
    for continuation in held { continuation.resume() }
    held = []
  }
}
