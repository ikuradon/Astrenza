import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// A relay that keeps failing to connect is degraded (owner decision 2026-12-08): dropped from the plan, its authors
/// moved to other relays in one replan, and planned again once its cooldown ended. Seeds 1-20, both stores; every run
/// checks the sync invariants and that the same seed gives the same log.
struct SyncDegradedScenarioTests {
  /// Relay 0 serves all three authors; each also has a relay of its own.
  static let table = [0: [0, 1], 1: [0, 2], 2: [0, 3]]

  static var config: SyncConfig {
    var config = SyncPool.config
    config.budget.isLimited = true
    config.budget.relays = 3
    config.budget.redundancy = 1
    return config
  }

  static func plans(_ world: World) -> [OutboxPlan] {
    world.syncRecords.reports.compactMap { if case .planned(let plan) = $0 { plan } else { nil } }
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func aRelayThatKeepsFailingIsDroppedReplannedOnceAndComesBack(store: WorldStore, seed: UInt64) throws {
    let failing = SyncPool.relays[0]
    let others = Array(SyncPool.relays[1...3])
    var duringCooldown: [OutboxPlan] = []
    var degradedDuring: Set<RelayURL> = []
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(Self.table, relayCount: 4, seed: seed)
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.setUnreachable(true, relay: failing)
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(Self.table), config: Self.config)
      world.run(for: .minutes(2))
      duringCooldown = Self.plans(world)
      degradedDuring = Set(world.sync.map { Array($0.degraded.keys) } ?? [])
      world.setUnreachable(false, relay: failing)
      world.run(for: .minutes(6))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    // Planned at the start on relay 0, then exactly one replan moved every author to its other relay.
    #expect(duringCooldown.count == 2, "seed \(seed): \(duringCooldown.count) plans")
    #expect(duringCooldown.first?.relays == [failing], "seed \(seed)")
    let moved = try #require(duringCooldown.last)
    #expect(Set(moved.relays) == Set(others), "seed \(seed): \(moved.relays)")
    for (author, relays) in Self.table {
      #expect(moved.relaysByAuthor[SyncPool.keys[author]] == [SyncPool.relays[relays[1]]], "seed \(seed)")
    }
    #expect(degradedDuring == [failing], "seed \(seed)")
    // After the cooldown relay 0 is a candidate again and wins on gain; it was reached and resumed.
    let plans = Self.plans(world)
    #expect(plans.count == 3, "seed \(seed): \(plans.count) plans")
    #expect(sync.plan.relays == [failing], "seed \(seed): \(sync.plan.relays)")
    #expect(sync.degraded.isEmpty, "seed \(seed)")
    #expect(sync.statuses[failing]?.link == .open, "seed \(seed)")
    #expect(sync.relays[failing]?.live != nil, "seed \(seed): no live stream on the restored relay")
    #expect(world.resumeResults[failing]?.isEmpty == false, "seed \(seed): the restored relay never resumed")
  }

  /// A relay that wants fewer connections says so at once, and is left alone as long as it says, whatever the path does.
  @Test(arguments: WorldStore.all, Pool.seeds)
  func thePeopleOfARefusingRelayAreReadElsewhereAtOnceAndComeBack(store: WorldStore, seed: UInt64) throws {
    let refusing = SyncPool.relays[0]
    var early: OutboxPlan?
    var asked = 0
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(Self.table, relayCount: 4, seed: seed)
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.setRefusal(ConnectionEnd(status: 429, retryAfter: .minutes(4)), relay: refusing)
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(Self.table), config: Self.config)
      world.run(for: .seconds(3))
      early = world.sync?.plan
      world.setRefusal(nil, relay: refusing)
      for _ in 0..<5 {
        world.setPath(available: false)
        world.run(for: .seconds(2))
        world.setPath(available: true)
        world.syncInput(.resume)
        world.run(for: .seconds(30))
      }
      asked = Self.attempts(world, refusing)
      world.run(for: .minutes(3))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    #expect(early?.relays.contains(refusing) == false, "seed \(seed)")
    for (author, relays) in Self.table {
      #expect(early?.relaysByAuthor[SyncPool.keys[author]] == [SyncPool.relays[relays[1]]], "seed \(seed)")
    }
    #expect(asked == 1, "seed \(seed): asked \(asked) times while it refused")
    let sync = try #require(world.sync)
    #expect(sync.refusing.isEmpty && sync.degraded.isEmpty, "seed \(seed)")
    #expect(sync.plan.relays == [refusing], "seed \(seed): \(sync.plan.relays)")
    #expect(sync.relays[refusing]?.live != nil && sync.statuses[refusing]?.link == .open, "seed \(seed)")
  }

  private static func attempts(_ world: World, _ relay: RelayURL) -> Int {
    world.records.log.count { $0.hasSuffix(" \(relay.string) open") }
  }
}
