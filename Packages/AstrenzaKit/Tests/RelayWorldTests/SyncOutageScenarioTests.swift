import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// Every relay unreachable for 40 s while the network path stays available (Wi-Fi without upstream, a captive portal):
/// the cause is our network (decision 0002, "Transport"), so no relay is degraded and the plan stays whole; the relays
/// reconnect on their own backoff and deliver again, with no five-minute hole (review r1 F1). Seeds 1-20, both stores.
struct SyncOutageScenarioTests {
  static let table = [0: [0, 1], 1: [0, 2], 2: [0, 3]]
  static let note = SyncPool.authors[1].sign(createdAt: World.epoch + 300, kind: 1, content: "after the outage")

  static func plans(_ world: World) -> [OutboxPlan] {
    world.syncRecords.reports.compactMap { if case .planned(let plan) = $0 { plan } else { nil } }
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func aShortOutageOfEveryRelayKeepsThePlan(store: WorldStore, seed: UInt64) throws {
    let relays = Array(SyncPool.relays[0...3])
    var degradedDuring: [RelayURL] = []
    var plansBefore = 0
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(Self.table, relayCount: 4, seed: seed)
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(Self.table), config: SyncPool.config)
      world.run(for: .minutes(2))
      plansBefore = Self.plans(world).count
      for relay in relays {
        world.setUnreachable(true, relay: relay)
        world.relayDrops(relay)
      }
      world.run(for: .seconds(40))
      degradedDuring = world.sync.map { Array($0.degraded.keys) } ?? []
      for relay in relays { world.setUnreachable(false, relay: relay) }
      world.run(for: .seconds(60))
      world.relayPublishes(Self.note, on: relays[2])
      world.run(for: .seconds(30))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    #expect(degradedDuring.isEmpty, "seed \(seed): degraded \(degradedDuring)")
    let plans = Self.plans(world)
    #expect(plans.count <= plansBefore + 1, "seed \(seed): \(plans.count - plansBefore) replans")
    #expect(Set(sync.plan.relays) == Set(relays), "seed \(seed): \(sync.plan.relays)")
    #expect(sync.plan.unrouted.isEmpty, "seed \(seed)")
    for relay in relays {
      #expect(sync.statuses[relay]?.link == .open, "seed \(seed): \(relay) not open")
      #expect(sync.relays[relay]?.live != nil, "seed \(seed): \(relay) without a live stream")
    }
    #expect(try world.store.event(id: Self.note.id) != nil, "seed \(seed): the note after the outage was not delivered")
  }
}
