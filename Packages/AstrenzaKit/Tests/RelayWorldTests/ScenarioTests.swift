import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import StoreCore
import Testing

/// Seeded multi-relay scenarios in the world loop (decision 0002, M2b-2 exit), each over seeds 1-20.
struct ScenarioTests {
  static func mixedWorld(seed: UInt64, store: any SyncStore = InMemoryStore()) -> World {
    var random = SeededRandom(seed: seed)
    let setups = (0..<3).map { index -> WorldRelaySetup in
      var config = FakeRelayConfig(url: Pool.url(index))
      config.maxSubscriptions = Int(random.int64(in: 1...4))
      config.sendsHints = random.int64(in: 0...1) == 1
      return WorldRelaySetup(
        config: config, events: Pool.subset(&random), policy: index == 2 ? .lazy : .keep)
    }
    var world = World(seed: seed, relays: setups, store: store)
    world.broadcast(.foreground)
    return world
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func maxSubscriptionsIsNeverExceeded(store: WorldStore, seed: UInt64) throws {
    var world = Self.mixedWorld(seed: seed, store: try store.make())
    Workload().run(&world, seed: seed)
    for relay in world.relays {
      let fake = world.fakes[relay]
      let max = fake?.config.maxSubscriptions ?? .max
      #expect(fake?.overLimitREQs == 0, "seed \(seed) \(relay): REQs over max_subscriptions")
      #expect((fake?.peakSubscriptions ?? 0) <= max, "seed \(seed) \(relay)")
      #expect((world.sessions[relay]?.requests.peakActive ?? 0) <= max, "seed \(seed) \(relay)")
    }
    let fetches = world.records.submitted.filter { $0.value == .fetch }.keys
    #expect(fetches.allSatisfy { world.records.outcomes[$0] != nil }, "seed \(seed): every fetch ends")
    #expect(world.records.violations.isEmpty, "seed \(seed): \(world.records.violations)")
  }

  @Test(arguments: Pool.seeds)
  func liveAndOneShotRequestsNeverShareAREQ(seed: UInt64) {
    var world = Self.mixedWorld(seed: seed)
    Workload().run(&world, seed: seed)
    for (subscription, owners) in world.records.subscriptionOwners where owners != [RequestID("probe")] {
      #expect(Set(owners).count == 1, "seed \(seed): \(subscription) carried \(Set(owners))")
      let modes = Set(owners.compactMap { world.records.submitted[$0] })
      #expect(modes.count == 1, "seed \(seed): \(subscription) mixed \(modes)")
    }
    #expect(world.records.subscriptionOwners.count > 5, "seed \(seed): the workload sent REQs")
    #expect(world.records.violations.isEmpty, "seed \(seed): \(world.records.violations)")
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func noRangeIsCompleteWhileTheRelayHoldsUnfetchedEvents(store: WorldStore, seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    var setups: [WorldRelaySetup] = []
    for index in 0..<3 {
      var config = FakeRelayConfig(url: Pool.url(index))
      // Relay 0 always has a silent cap below the cluster size, so its cluster second must stay partial.
      config.silentCap = index == 0 ? 2 : (random.int64(in: 0...1) == 1 ? Int(random.int64(in: 2...6)) : nil)
      config.maxLimit = random.int64(in: 0...1) == 1 ? Int(random.int64(in: 4...12)) : nil
      config.sendsHints = random.int64(in: 0...2) == 0
      config.maxSubscriptions = Int(random.int64(in: 1...3))
      setups.append(WorldRelaySetup(config: config, events: index == 0 ? Pool.notes : Pool.subset(&random)))
    }
    var world = World(seed: seed, relays: setups, store: try store.make())
    world.broadcast(.foreground)
    for relay in world.relays {
      world.startPager(
        relay: relay, filter: Pool.notesFilter, until: Pool.newest + 10, pageLimit: Int(random.int64(in: 3...8)))
    }
    world.run(for: .minutes(30))
    for pager in world.pagers {
      #expect(pager.status != .paging, "seed \(seed) \(pager.relay): pager still running")
    }
    for interval in world.records.completed {
      // Seen from this relay, not just stored from any relay.
      let held = world.relayHolds(interval).map(\.id)
      let unfetched = try held.filter { !(try world.store.relays(seen: $0).contains(interval.relay)) }
      #expect(unfetched.isEmpty, "seed \(seed): \(interval) complete but \(unfetched.count) unfetched")
    }
    let capped = Pool.url(0)
    #expect(!world.records.completed.contains { $0.relay == capped }, "seed \(seed): a saturated second completed")
    let stall = world.pagers.first { $0.relay == capped }?.status
    #expect(
      { if case .stalled(.saturatedSecond) = stall { true } else { false } }(),
      "seed \(seed): \(String(describing: stall))")
    #expect(world.records.violations.isEmpty, "seed \(seed): \(world.records.violations)")
  }

  @Test(arguments: Pool.seeds)
  func backoffResetsOnlyAfterAHealthyConnection(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    var flaky = FakeRelayConfig(url: Pool.url(0))
    flaky.dropAfterMessages = Int(random.int64(in: 2...8))
    let steady = FakeRelayConfig(url: Pool.url(1))
    var world = World(
      seed: seed,
      relays: [
        WorldRelaySetup(config: flaky, events: Pool.subset(&random)),
        WorldRelaySetup(config: steady, events: Pool.subset(&random)),
      ])
    world.broadcast(.foreground)
    for _ in 0..<60 {
      world.run(for: .seconds(random.int64(in: 1...40)))
      let relay = Pool.url(Int(random.int64(in: 0...1)))
      switch random.int64(in: 0...9) {
      case 0: world.setUnreachable(true, relay: relay)
      case 1: world.setUnreachable(false, relay: relay)
      case 2: world.relayDrops(relay)
      default:
        world.submit(
          RequestSpec(id: world.nextRequestID("fetch"), mode: .fetch, filters: [Pool.filter(&random)]), to: relay)
      }
    }
    world.setUnreachable(false, relay: Pool.url(0))
    world.setUnreachable(false, relay: Pool.url(1))
    world.run(for: .minutes(10))
    #expect(world.records.violations.isEmpty, "seed \(seed): \(world.records.violations)")
    let health = world.records.health.values.flatMap { $0 }
    #expect(health.contains { $0.hasSuffix("failing(true)") }, "seed \(seed): the scenario saw failures")
    #expect(health.contains { $0.hasSuffix("healthy") }, "seed \(seed): the scenario saw a healthy connection")
  }

  @Test(arguments: Pool.seeds)
  func authOnlyAfterARefusalOnlyWithPermissionAndReplayedOnce(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    let answers: [AuthAnswer?] = [.allow, .deny, nil]
    func authRelay(_ index: Int, _ context: AuthContext, answer: AuthAnswer? = nil) -> WorldRelaySetup {
      var config = FakeRelayConfig(url: Pool.url(index))
      config.authRequiredForReads = true
      config.challengeOnConnect = random.int64(in: 0...1) == 1
      config.maxSubscriptions = Int(random.int64(in: 2...4))
      return WorldRelaySetup(config: config, events: Pool.subset(&random), auth: context, userAnswer: answer)
    }
    let setups = [
      authRelay(0, AuthContext(isOwnRelay: true, hasSigner: true)),
      authRelay(1, AuthContext(isOwnRelay: false, hasSigner: true), answer: answers[Int(random.int64(in: 0...2))]),
      authRelay(2, AuthContext(isOwnRelay: false, rememberedAnswer: .deny, hasSigner: true)),
      authRelay(3, AuthContext(isOwnRelay: false, rememberedAnswer: .allow, hasSigner: true)),
      WorldRelaySetup(config: FakeRelayConfig(url: Pool.url(4)), events: Pool.subset(&random)),
    ]
    var world = World(seed: seed, relays: setups)
    world.broadcast(.foreground)
    Workload(drops: true, steps: 30).run(&world, seed: seed)
    var replayedToEOSE = 0
    for (index, setup) in setups.enumerated() {
      let relay = setup.config.url
      let fake = world.fakes[relay]
      #expect(fake?.unpromptedAuths == 0, "seed \(seed) \(relay): AUTH before any refusal")
      let permitted =
        setup.auth.isOwnRelay || setup.auth.rememberedAnswer == .allow || (index == 1 && setup.userAnswer == .allow)
      if !permitted {
        #expect(fake?.authEventsReceived.isEmpty == true, "seed \(seed) \(relay): AUTH without permission")
      }
      // One question at a time per relay and account: a new connection may ask again only after withdrawing it.
      let asked = world.records.askedUser.filter { $0 == relay }.count
      let mostOpen = world.records.mostOpenPrompts[relay] ?? 0
      #expect(mostOpen <= 1, "seed \(seed) \(relay): \(mostOpen) questions open at once")
      if index != 1 { #expect(asked == 0, "seed \(seed) \(relay): asked although the answer is known") }
      // Each refused request is replayed at most once per connection: at most two REQs per subscription id.
      for (number, reqs) in world.reqsPerConnection(relay).enumerated() {
        #expect(reqs.values.allSatisfy { $0 <= 2 }, "seed \(seed) \(relay) connection \(number): \(reqs)")
      }
      // On a relay that may authenticate, a fetch refused for AUTH is replayed and ends with EOSE (or is interrupted
      // by a drop); it is never left waiting or ended as refused.
      guard permitted, setup.config.authRequiredForReads else { continue }
      for id in world.refusedForAuth(relay) where world.records.submitted[id] == .fetch {
        let ends = world.records.outcomes[id]?.ends ?? []
        #expect(!ends.isEmpty, "seed \(seed) \(id): never ended")
        #expect(ends.allSatisfy { $0.isEOSE || $0 == .interrupted }, "seed \(seed) \(id): \(ends)")
        if world.records.outcomes[id]?.allEOSE == true { replayedToEOSE += 1 }
      }
    }
    #expect(world.records.authenticated.contains(Pool.url(0)), "seed \(seed): own relay authenticated")
    #expect(replayedToEOSE > 0, "seed \(seed): no refused fetch was replayed to its EOSE")
    #expect(world.records.violations.isEmpty, "seed \(seed): \(world.records.violations)")
  }

  @Test(arguments: Pool.seeds)
  func aReadOnlyAccountNeverAuthenticatesAndReportsTheRoute(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    var config = FakeRelayConfig(url: Pool.url(0))
    config.authRequiredForReads = true
    config.challengeOnConnect = true
    var world = World(
      seed: seed,
      relays: [
        WorldRelaySetup(
          config: config, events: Pool.subset(&random), auth: AuthContext(isOwnRelay: true, hasSigner: false)),
        WorldRelaySetup(config: FakeRelayConfig(url: Pool.url(1)), events: Pool.subset(&random)),
      ], signer: nil)
    world.broadcast(.foreground)
    Workload(drops: false, steps: 20).run(&world, seed: seed)
    #expect(world.fakes[Pool.url(0)]?.authEventsReceived.isEmpty == true, "seed \(seed)")
    let refusedThere = world.records.outcomes.filter { id, outcome in
      outcome.ends.contains(.refused("AUTH needs a signer")) && world.records.submitted[id] != nil
    }
    let sentThere = world.wire(Pool.url(0), ">").contains { $0.hasPrefix("[\"REQ\"") }
    if sentThere {
      #expect(world.records.cannotServe.contains(Pool.url(0)), "seed \(seed): route not reported")
      #expect(!refusedThere.isEmpty, "seed \(seed): refused requests ended")
    }
  }

  @Test(arguments: Pool.seeds)
  func noticesAreHandledAndEndTheRequestTheyName(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    var config = FakeRelayConfig(url: Pool.url(0))
    config.unrelatedNoticeEvery = Int(random.int64(in: 2...5))
    config.unknownMessageTypes = ["COUNT"]
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: Pool.subset(&random))])
    world.broadcast(.foreground)
    Workload(counts: true, drops: false, steps: 40).run(&world, seed: seed)
    let notices = world.wire(Pool.url(0), "<").filter { $0.hasPrefix("[\"NOTICE\"") }.count
    #expect(notices > 0, "seed \(seed): the relay sent notices")
    #expect(world.records.noticesReceived[Pool.url(0)] == notices, "seed \(seed): every NOTICE surfaced")
    for (id, mode) in world.records.submitted where id.raw.hasPrefix("count") {
      #expect(mode == .fetch)
      let ends = world.records.outcomes[id]?.ends ?? []
      #expect(ends == [.refused("ERROR: unknown message type COUNT")], "seed \(seed) \(id): \(ends)")
    }
    let fetches = world.records.submitted.keys.filter { $0.raw.hasPrefix("fetch") }
    #expect(fetches.allSatisfy { world.records.outcomes[$0]?.allEOSE == true }, "seed \(seed): fetches unaffected")
  }

  @Test(arguments: Pool.seeds)
  func eoseNeverOvertakesTheEventsBeforeIt(seed: UInt64) {
    var world = Self.mixedWorld(seed: seed)
    Workload().run(&world, seed: seed)
    for relay in world.relays {
      // Count EVENTs per subscription before its EOSE on the wire, as the relay sent them.
      var sentBeforeEOSE: [String: Int] = [:]
      var ended: Set<String> = []
      for line in world.wire(relay, "<") {
        let parts = line.split(separator: ",", maxSplits: 2)
        guard parts.count >= 2 else { continue }
        let subscription = parts[1].trimmingQuotes
        if line.hasPrefix("[\"EVENT\""), !ended.contains(subscription) { sentBeforeEOSE[subscription, default: 0] += 1 }
        if line.hasPrefix("[\"EOSE\"") { ended.insert(subscription) }
      }
      for subscription in ended where subscription.contains("-f") {
        guard let owner = world.records.subscriptionOwners["\(relay.string) \(subscription)"]?.last,
          let trail = world.records.requestTrail[owner], world.records.outcomes[owner]?.allEOSE == true
        else { continue }
        let finishedAt = trail.firstIndex(of: "finished") ?? trail.count
        #expect(!trail[finishedAt...].contains { $0.hasPrefix("event") }, "seed \(seed) \(owner): event after EOSE")
        let delivered = trail[..<finishedAt].filter { $0.hasPrefix("event") }.count
        #expect(delivered == sentBeforeEOSE[subscription, default: 0], "seed \(seed) \(owner): events lost or added")
      }
    }
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func theSameSeedGivesTheSameMessageLog(store: WorldStore, seed: UInt64) throws {
    func run(_ seed: UInt64) throws -> String {
      var world = Self.mixedWorld(seed: seed, store: try store.make())
      Workload(counts: true).run(&world, seed: seed)
      for relay in world.relays {
        world.startPager(relay: relay, filter: Pool.notesFilter, until: Pool.newest + 10, pageLimit: 5)
      }
      world.run(for: .minutes(10))
      return world.records.logText
    }
    let first = try run(seed)
    #expect(try first == run(seed), "seed \(seed): logs differ")
    #expect(try first != run(seed + 100), "seed \(seed): a different seed gives a different run")
    #expect(first.split(separator: "\n").count > 50)
  }
}

extension Substring {
  fileprivate var trimmingQuotes: String { String(filter { $0 != "\"" }) }
}
