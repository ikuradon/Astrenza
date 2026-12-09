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

  /// The three relays of the plan go down while three other relays last reported healthy (review r2): the others are
  /// not current, so the outage is still ours and the plan stays whole.
  @Test(arguments: WorldStore.all, Pool.seeds)
  func anOutageOfThePlanAmongOtherHealthyRelaysKeepsThePlan(store: WorldStore, seed: UInt64) throws {
    let table = [0: [0, 1], 1: [0, 2], 2: [1, 2]]
    let relays = Array(SyncPool.relays[0...2])
    var degradedDuring: [RelayURL] = []
    var planDuring: [RelayURL] = []
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(table, relayCount: 6, seed: seed)
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: SyncPool.config)
      world.run(for: .minutes(2))
      for relay in relays {
        world.setUnreachable(true, relay: relay)
        world.relayDrops(relay)
      }
      world.run(for: .seconds(40))
      degradedDuring = world.sync.map { Array($0.degraded.keys) } ?? []
      planDuring = world.sync?.plan.relays ?? []
      for relay in relays { world.setUnreachable(false, relay: relay) }
      world.run(for: .seconds(60))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    #expect(degradedDuring.isEmpty, "seed \(seed): degraded \(degradedDuring)")
    #expect(Set(planDuring) == Set(relays), "seed \(seed): \(planDuring)")
    #expect(Set(sync.plan.relays) == Set(relays), "seed \(seed): \(sync.plan.relays)")
    for relay in relays {
      #expect(sync.statuses[relay]?.link == .open, "seed \(seed): \(relay) not open")
      #expect(sync.relays[relay]?.live != nil, "seed \(seed): \(relay) without a live stream")
    }
  }

  /// Every relay goes down, but the dead sockets are noticed 20 s apart (review r2): the first relays look like their
  /// own fault and may be degraded; once the outage shows they are candidates again, and after it the plan is whole.
  @Test(arguments: WorldStore.all, Pool.seeds)
  func anOutageNoticedRelayByRelayEndsWithTheWholePlan(store: WorldStore, seed: UInt64) throws {
    let relays = Array(SyncPool.relays[0...3])
    var degradedAtTheEnd: [RelayURL] = []
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(Self.table, relayCount: 4, seed: seed)
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(Self.table), config: SyncPool.config)
      world.run(for: .minutes(2))
      for relay in relays { world.setUnreachable(true, relay: relay) }
      for relay in relays {
        world.relayDrops(relay)
        world.run(for: .seconds(20))
      }
      degradedAtTheEnd = world.sync.map { Array($0.degraded.keys) } ?? []
      for relay in relays { world.setUnreachable(false, relay: relay) }
      world.run(for: .seconds(60))
      world.relayPublishes(Self.note, on: relays[2])
      world.run(for: .seconds(30))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    #expect(degradedAtTheEnd.isEmpty, "seed \(seed): still degraded \(degradedAtTheEnd)")
    #expect(sync.degraded.isEmpty, "seed \(seed)")
    #expect(Set(sync.plan.relays) == Set(relays), "seed \(seed): \(sync.plan.relays)")
    #expect(sync.plan.unrouted.isEmpty, "seed \(seed): \(sync.plan.unrouted)")
    for relay in relays {
      #expect(sync.statuses[relay]?.link == .open, "seed \(seed): \(relay) not open")
      #expect(sync.relays[relay]?.live != nil, "seed \(seed): \(relay) without a live stream")
    }
    #expect(try world.store.event(id: Self.note.id) != nil, "seed \(seed): the note after the outage was not delivered")
  }
}

/// Every relay goes down for a minute and they answer again 10 s apart: the failures of the outage were ours, so the
/// relays that answer after the first one are not degraded for them, and the plan is whole after.
struct SyncStaggeredRecoveryScenarioTests {
  @Test(arguments: WorldStore.all, Pool.seeds)
  func relaysThatAnswerLaterAreNotLeftDegraded(store: WorldStore, seed: UInt64) throws {
    let relays = Array(SyncPool.relays[0...3])
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(SyncOutageScenarioTests.table, relayCount: 4, seed: seed)
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(SyncOutageScenarioTests.table), config: SyncPool.config)
      world.run(for: .minutes(2))
      for relay in relays {
        world.setUnreachable(true, relay: relay)
        world.relayDrops(relay)
      }
      world.run(for: .seconds(61))
      for relay in relays {
        world.setUnreachable(false, relay: relay)
        world.run(for: .seconds(10))
      }
      world.run(for: .seconds(60))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    #expect(sync.degraded.isEmpty, "seed \(seed): left degraded \(sync.degraded.keys.sorted())")
    #expect(Set(sync.plan.relays) == Set(relays), "seed \(seed): \(sync.plan.relays)")
    for relay in relays {
      #expect(sync.statuses[relay]?.link == .open, "seed \(seed): \(relay) not open")
    }
  }
}

/// A plan of one relay and a 40 s outage: the outage guard has no second relay to compare, so the relay
/// is never degraded instead; the plan keeps it during the outage, and it reconnects and reads again after.
struct SyncLoneRelayScenarioTests {
  static let table = [0: [0], 1: [0]]
  static let note = SyncPool.authors[1].sign(createdAt: World.epoch + 300, kind: 1, content: "after the lone outage")

  @Test(arguments: WorldStore.all, Pool.seeds)
  func aShortOutageKeepsAOneRelayPlan(store: WorldStore, seed: UInt64) throws {
    let relay = SyncPool.relays[0]
    var planDuring: [RelayURL] = []
    var degradedDuring: [RelayURL] = []
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(Self.table, relayCount: 1, seed: seed)
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(Self.table), config: SyncPool.config)
      world.run(for: .minutes(2))
      world.setUnreachable(true, relay: relay)
      world.relayDrops(relay)
      world.run(for: .seconds(40))
      planDuring = world.sync?.plan.relays ?? []
      degradedDuring = world.sync.map { Array($0.degraded.keys) } ?? []
      world.setUnreachable(false, relay: relay)
      world.run(for: .seconds(60))
      world.relayPublishes(Self.note, on: relay)
      world.run(for: .seconds(30))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    #expect(degradedDuring.isEmpty, "seed \(seed): degraded \(degradedDuring)")
    #expect(planDuring == [relay], "seed \(seed): \(planDuring)")
    #expect(sync.plan.relays == [relay], "seed \(seed): \(sync.plan.relays)")
    #expect(sync.plan.unrouted.isEmpty, "seed \(seed): \(sync.plan.unrouted)")
    #expect(sync.statuses[relay]?.link == .open, "seed \(seed)")
    #expect(sync.relays[relay]?.live != nil, "seed \(seed): no live stream")
    #expect(try world.store.event(id: Self.note.id) != nil, "seed \(seed): the note after the outage was not delivered")
  }
}
