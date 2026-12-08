import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// The sync machine over the store protocols in the world loop (decision 0002, M2b-3 shell line): after a store
/// failure no coverage is recorded over the events that were not stored, with both stores.
struct SyncStoreScenarioTests {
  @Test(arguments: WorldStore.all, Pool.seeds)
  func noCoverageIsRecordedOverEventsThatWereNotStored(store: WorldStore, seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    let table = [0: [0], 1: [0], 2: [0]]
    let setups = SyncPool.setups(table, relayCount: 1, seed: seed)
    let window = (World.epoch - SyncPool.config.initialWindow)...World.epoch
    let inWindow = setups[0].events.filter { window.contains($0.createdAt) }
    let failing = inWindow[Int(random.int64(in: 0...Int64(inWindow.count - 1)))]
    let failingStore = FailingWritesStore(base: try store.make(), failing: [failing.id])
    var world = World(seed: seed, relays: setups, signer: nil, store: failingStore)
    world.broadcast(.foreground)
    world.startSync(SyncPool.setup(table), config: SyncPool.config)
    world.run(for: .minutes(2))

    let relay = SyncPool.relays[0]
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    #expect(Set(world.syncRecords.unstored) == [failing.id], "seed \(seed)")
    #expect(world.syncRecords.recorded.allSatisfy { $0.since > failing.createdAt }, "seed \(seed)")
    #expect(world.resumeResults[relay] == [.gap(window.lowerBound...failing.createdAt)], "seed \(seed)")
    let sync = try #require(world.sync)
    let gaps = GapReport.compute(
      plan: sync.plan, routes: sync.routes, coverage: try world.storedCoverage(), window: window)
    #expect(gaps.rows == [window.lowerBound...failing.createdAt], "seed \(seed): the failed event stays in a gap")
    #expect(try world.storedCoverage() == sync.coverage, "seed \(seed): the machine's coverage is the store's")
  }

  @Test(arguments: Pool.seeds)
  func theSameSeedGivesTheSameLog(seed: UInt64) throws {
    func run() throws -> World {
      let table = [0: [0, 1], 1: [1], 2: [0, 2], 3: [2]]
      var world = World(seed: seed, relays: SyncPool.setups(table, relayCount: 3, seed: seed), signer: nil)
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: SyncPool.config)
      world.run(for: .minutes(3))
      return world
    }
    let first = try run()
    let second = try run()
    #expect(first.records.logText == second.records.logText, "seed \(seed)")
    #expect(first.records.log.contains { $0.contains(" sync planned") })
    let problems = try first.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
  }
}
