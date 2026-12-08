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

/// The shell's ordering rules around `stop()` and the retention slot (decision 0002, M2b-5b shell rules), each with the
/// order held at the point that matters.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellOrderingTests {
  typealias Fix = SyncFixtures

  static var policy: RetentionPolicy { RetentionPolicy(before: Fix.now - 1000, accounts: [Fix.account.publicKey]) }

  /// `stop()` comes in the middle of the home sync's first command list (while a session open is checked): the rest of
  /// that list does not run, so no request goes out, no filter shape is recorded and no timer is scheduled after it.
  @Test func noCommandOfTheListRunsAfterStop() async throws {
    let bed = try SyncWorld.twoRelays(budget: 5)
    await bed.sync.discover()
    await bed.settle()
    let gate = Gate()
    await bed.sync.holdSessionChecks { await gate.pass() }
    let starting = Task { await bed.sync.startHome() }
    guard await spin(until: { await gate.holding > 0 }) else { return }
    await bed.sync.stop()
    await gate.release()
    await starting.value
    #expect(await bed.sync.timers.pendingKeys.isEmpty)
    let shapes = try await bed.store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM filter_shape") }
    #expect(shapes == 0)
  }

  /// A retention request that arrives while an eviction runs is handled after the machine took that eviction's read
  /// back (fed at once, before any input queued meanwhile), so it opens a slot of its own instead of being dropped as a
  /// request while one runs.
  @Test func theReadBackIsFedBeforeInputsQueuedDuringTheEviction() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    let gate = Gate()
    await bed.sync.writer.holdEvictions { await gate.pass() }
    let first = Task { await bed.sync.requestRetention(Self.policy) }
    guard await spin(until: { await gate.holding > 0 }) else { return }
    await bed.sync.requestRetention(Self.policy)
    await gate.release()
    await first.value
    await bed.settle()
    let slots = await bed.state.notes.filter { if case .retention = $0 { true } else { false } }
    #expect(slots.count == 2, "\(slots)")
  }

  /// The slot runs once the commands of the input that opened it ran, outside every command list.
  @Test func theSlotRunsAfterTheCommandsOfItsInput() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    let depths = Mutex<[Int]>([])
    let sync = bed.sync
    await bed.sync.writer.holdEvictions {
      let depth = await sync.commandLists
      depths.withLock { $0.append(depth) }
    }
    await bed.sync.requestRetention(Self.policy)
    await bed.settle()
    #expect(depths.withLock { $0 } == [0])
  }

  /// The eviction's transaction fails (nothing changed): the slot still ends, the machine keeps its coverage, the
  /// failure is noted, and paging is not held for good.
  @Test func aFailedEvictionEndsTheSlot() async throws {
    let bed = try SyncWorld.twoRelays(budget: 5)
    let old = Fix.authors[0].sign(createdAt: Fix.now - 2000, kind: 1, content: "shell old")
    _ = try bed.store.ingest([old], from: nil)
    await bed.discoverAndStart()
    let before = try #require(await bed.sync.machine?.coverage)
    try await bed.store.database.write { db in
      try db.execute(
        sql: "CREATE TEMP TRIGGER refuse_eviction BEFORE DELETE ON event BEGIN SELECT RAISE(FAIL, 'refused'); END")
    }
    await bed.sync.requestRetention(Self.policy)
    await bed.settle()
    #expect(try bed.store.event(id: old.id) != nil, "nothing evicted")
    #expect(await bed.state.notes.contains { if case .retentionFailed = $0 { true } else { false } })
    let machine = try #require(await bed.sync.machine)
    #expect(machine.retention == .idle)
    #expect(machine.canPage)
    #expect(machine.coverage == before)
    await bed.sync.resume()
    await bed.settle()
    #expect(await bed.state.relays[Fix.relayA]?.resumeResults.isEmpty == false, "paging goes on")
  }
}
