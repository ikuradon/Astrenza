import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// A relay that rate-limits a gap fill's requests (decision 0002, "Gap load"): the transport sends each again after
/// the wait, the fill goes on, and its stop log says the relay rate-limited it, with the delay the relay gave. Seeds
/// 1-20; every run checks the sync invariants and that the same seed gives the same log.
struct SyncRateLimitScenarioTests {
  @Test(arguments: WorldStore.all, Pool.seeds)
  func aFillsRateLimitedRequestsAreInItsStopLog(store: WorldStore, seed: UInt64) throws {
    let table = [0: [0], 1: [0]]
    let relay = SyncPool.relays[0]
    var fill = 0
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(table, relayCount: 1, seed: seed) { _, config in
        // Every piece takes two REQs at least (no `finish` hint), so every second REQ hits one of the fill's.
        config.sendsHints = false
        config.rateLimitEvery = 2
        config.rateLimitParams = "2000"
      }
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: SyncPool.config)
      world.run(for: .minutes(2))
      world.syncInput(.fillGap(GapFillRequest((World.epoch - 6 * 3600)...World.epoch)))
      fill = world.sync?.fills ?? 0
      world.run(for: .minutes(3))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    #expect(sync.ranges.isEmpty, "seed \(seed): ranges left paging")
    #expect(sync.gapStops.asked(of: fill) != nil, "seed \(seed): the fill asked nothing")
    let limit = sync.gapStops.rateLimits(of: fill)[relay]
    #expect(limit?.relayDelay == .seconds(2), "seed \(seed): \(String(describing: limit))")
    #expect((limit?.wait ?? .zero) >= .seconds(2), "seed \(seed)")
  }
}
