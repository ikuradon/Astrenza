import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// The home sync in the world loop (decision 0002, M2b-5), seeds 1-20, several fake relays, both stores where the
/// scenario reads the store. Every run checks the sync invariants (`syncViolations`) and that the same seed gives the
/// same log.
struct SyncScenarioTests {
  // MARK: - Multi-relay outbox

  @Test(arguments: WorldStore.all, Pool.seeds)
  func multiRelayOutboxReadsEachAuthorFromItsChosenRelays(store: WorldStore, seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    var table: [Int: [Int]] = [:]
    for author in 0..<8 {
      let count = Int(random.int64(in: 1...3))
      table[author] = Array(Set((0..<count).map { _ in Int(random.int64(in: 0...5)) })).sorted()
    }
    var config = SyncPool.config
    config.budget.isLimited = true
    config.budget.relays = 4
    let live = SyncPool.authors[0].sign(createdAt: World.epoch + 90, kind: 1, content: "live note")
    let world = try repeatable(seed: seed) {
      var world = World(
        seed: seed, relays: SyncPool.setups(table, relayCount: 6, seed: seed), signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: config)
      world.run(for: .seconds(90))
      if let relay = world.sync?.plan.relaysByAuthor[SyncPool.keys[0]]?.first { world.relayPublishes(live, on: relay) }
      world.run(for: .seconds(30))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let plan = try #require(world.sync?.plan)
    #expect(plan.relays.count <= 4)
    #expect(world.resumeResults.values.allSatisfy { $0 == [.complete] }, "seed \(seed): \(world.resumeResults)")
    #expect(Set(world.resumeResults.keys) == Set(plan.relays.filter { !(plan.authorsByRelay[$0] ?? []).isEmpty }))
    // Every chosen relay delivered what it holds of its authors in the window.
    for (relay, authors) in plan.authorsByRelay {
      let held =
        world.fakes[relay]?.events.filter {
          authors.contains($0.pubkey) && world.syncWindow.contains($0.createdAt)
        } ?? []
      for event in held { #expect(try world.store.event(id: event.id) != nil, "seed \(seed): \(relay) missed one") }
    }
    let gaps = try world.storedGaps(world.syncWindow)
    #expect(gaps.missing.isEmpty, "seed \(seed): \(gaps.missing.count) authors with gaps")
    #expect(gaps.listed == plan.unrouted, "seed \(seed)")
    if plan.relaysByAuthor[SyncPool.keys[0]] != nil {
      #expect(try world.store.event(id: live.id) != nil, "seed \(seed): the live stream delivered the new note")
    }
  }

  // MARK: - Discovery

  static let accountSigner = TestSigner(label: "world-account")

  /// Bootstrap relays holding the account's lists and the followees' relay lists, outbox relays holding notes.
  static func discoveryWorld(seed: UInt64, store: any SyncStore) -> World {
    var random = SeededRandom(seed: seed)
    let bootstrap = BootstrapRelays.defaults
    let fallback = BootstrapRelays.fallback(bootstrap)
    func pick() -> RelayURL { fallback[Int(random.int64(in: 0...Int64(fallback.count - 1)))] }
    let (followA, followB, followC) = (SyncPool.authors[0], SyncPool.authors[1], SyncPool.authors[2])
    let follows = SyncPool.keys[0..<4].map { ["p", $0.hex] as NostrKit.Tag }
    var held: [RelayURL: [Event]] = [:]
    held[pick(), default: []].append(accountSigner.sign(createdAt: 500, kind: 3, tags: follows, content: ""))
    held[BootstrapRelays.indexes[0], default: []].append(
      accountSigner.sign(createdAt: 500, kind: 3, tags: follows, content: ""))
    held[pick(), default: []].append(
      accountSigner.sign(createdAt: 500, kind: 10_002, tags: [["r", "wss://outbox-f.example", "read"]], content: ""))
    // A: an older kind 10002 (only on the index) wins over a newer kind 3 map.
    held[BootstrapRelays.indexes[0], default: []] += [
      followA.sign(createdAt: 100, kind: 10_002, tags: [["r", "wss://outbox-a.example"]], content: ""),
      followA.sign(createdAt: 900, kind: 3, tags: [], content: #"{"wss://outbox-e.example":{}}"#),
    ]
    // B: no kind 10002; its kind 3 map has one write relay.
    held[pick(), default: []].append(
      followB.sign(
        createdAt: 300, kind: 3, tags: [],
        content: #"{"wss://outbox-b.example":{"write":true},"wss://outbox-e.example":{"write":false}}"#))
    // C: malformed kind 3 content, a kind 0 with a NIP-05 address: the NIP-05 relays route it.
    held[pick(), default: []] += [
      followC.sign(createdAt: 300, kind: 3, tags: [], content: "not a relay map"),
      followC.sign(createdAt: 300, kind: 0, tags: [], content: #"{"nip05":"c@example.com"}"#),
    ]
    // D posts on every bootstrap relay but the index relays.
    for relay in fallback { held[relay, default: []] += SyncPool.notes[3] }
    var setups = bootstrap.map { relay in
      WorldRelaySetup(
        config: FakeRelayConfig(url: relay), events: held[relay] ?? [], policy: .lazy, auth: SyncPool.readOnly)
    }
    for (index, author) in [(0, 0), (1, 1), (2, 2), (4, 0), (5, -1)] {
      let notes = author >= 0 ? SyncPool.notes[author] + (index == 4 ? SyncPool.notes[1] : []) : []
      setups.append(
        WorldRelaySetup(
          config: FakeRelayConfig(url: SyncPool.relays[index]), events: notes, policy: .lazy, auth: SyncPool.readOnly))
    }
    var world = World(seed: seed, relays: setups, signer: nil, store: store)
    world.nip05Answers = [followC.publicKey: ["wss://outbox-c.example"]]
    return world
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func discoveryFallsBackThroughAllFourSteps(store: WorldStore, seed: UInt64) throws {
    let world = try repeatable(seed: seed) {
      var world = Self.discoveryWorld(seed: seed, store: try store.make())
      world.broadcast(.foreground)
      world.startDiscovery(account: World.account, bootstrap: BootstrapRelays.defaults)
      world.run(for: .seconds(30))
      if let result = world.syncRecords.discoveryResult {
        world.startSync(
          SyncSetup(
            account: World.account, follows: result.follows, routes: result.routes, ownReadRelays: result.ownReadRelays,
            coverage: CoverageSnapshot(kinds: SyncPool.config.kinds)), config: SyncPool.config)
      }
      world.run(for: .minutes(2))
      return world
    }
    let result = try #require(world.syncRecords.discoveryResult, "seed \(seed): discovery did not finish")
    let keys = SyncPool.keys
    #expect(result.follows == Array(keys[0..<4]))
    #expect(result.ownReadRelays == [SyncPool.relays[5]])
    #expect(result.routes[keys[0]] == AuthorRoute(author: keys[0], relays: [SyncPool.relays[0]], source: .relayList))
    #expect(result.routes[keys[1]] == AuthorRoute(author: keys[1], relays: [SyncPool.relays[1]], source: .contactList))
    #expect(result.routes[keys[2]] == AuthorRoute(author: keys[2], relays: [SyncPool.relays[2]], source: .nip05))
    #expect(
      result.routes[keys[3]]
        == AuthorRoute(
          author: keys[3], relays: BootstrapRelays.fallback(BootstrapRelays.defaults), source: .bootstrap))
    #expect(Set(world.syncRecords.nip05Lookups) == [keys[2], keys[3]])
    // Discovery asked only the bootstrap relays; the sync never reads an index relay or a relay no route names.
    for (subscription, owners) in world.records.subscriptionOwners
    where owners.contains(where: { $0.raw.hasPrefix("discovery-") }) {
      #expect(BootstrapRelays.defaults.contains { subscription.hasPrefix($0.string + " ") }, "seed \(seed)")
    }
    let read = Set(world.syncRecords.submitted.values)
    #expect(
      !read.contains(where: BootstrapRelays.isIndex) && !read.contains(SyncPool.relays[4]), "seed \(seed): \(read)")
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let gaps = try world.storedGaps(world.syncWindow)
    #expect(gaps.missing.isEmpty && gaps.listed.isEmpty, "seed \(seed): \(gaps)")
    for author in 0..<4 {
      for event in SyncPool.notes[author] where world.syncWindow.contains(event.createdAt) {
        #expect(try world.store.event(id: event.id) != nil, "seed \(seed): author \(author)")
      }
    }
  }

  // MARK: - Gaps

  @Test(arguments: WorldStore.all, Pool.seeds)
  func anAuthorIsListedDuringAnOutageAndItsGapClosesWhenItsRouteCompletes(store: WorldStore, seed: UInt64) throws {
    let table = [0: [0], 1: [0], 2: [1]]
    let unreachable = SyncPool.relays[1]
    var during = GapReport()
    let world = try repeatable(seed: seed) {
      var world = World(
        seed: seed, relays: SyncPool.setups(table, relayCount: 2, seed: seed), signer: nil, store: try store.make())
      world.setUnreachable(true, relay: unreachable)
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: SyncPool.config)
      world.run(for: .seconds(20))
      during = try world.storedGaps(world.syncWindow)
      world.setUnreachable(false, relay: unreachable)
      // Past the 5 min cooldown: the relay is one of two and fails alone (not our network), so its four failures in
      // the 20 s degrade it (owner decision 2026-12-08); dropped from the plan, it has no demand to reconnect and is
      // planned again when the cooldown ends.
      world.run(for: .minutes(6))
      return world
    }
    // Its only relay degraded, the author is listed as unreachable, not a gap row; its missing window is kept apart.
    #expect(during.missing.isEmpty, "seed \(seed): \(during.missing)")
    #expect(during.listed == [SyncPool.keys[2]: .unreachable], "seed \(seed)")
    #expect(during.unreachable[SyncPool.keys[2]] == [world.syncWindow], "seed \(seed)")
    #expect(world.stops(unreachable).contains(.stalled(.unreachable)), "seed \(seed)")
    // Back: the relay resumes from the window start and the gap closes.
    #expect(world.resumeResults[unreachable]?.last == .complete, "seed \(seed): \(world.resumeResults)")
    let after = try world.storedGaps(world.syncWindow)
    #expect(after.missing.isEmpty, "seed \(seed): \(after.missing)")
    #expect(after.listed.isEmpty, "seed \(seed): listed until the relay connected")
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
  }

  // MARK: - Resume

  @Test(arguments: WorldStore.all, Pool.seeds)
  func resumeWithAndWithoutAGap(store: WorldStore, seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    var config = SyncPool.config
    config.pageLimit = 5
    config.initialWindow = 600
    let table = [0: [0], 1: [1]]
    let (quiet, busy) = (SyncPool.relays[0], SyncPool.relays[1])
    let fewNotes = (0..<Int(random.int64(in: 1...4))).map { step in
      SyncPool.authors[0].sign(createdAt: World.epoch + 100 + Int64(step * 13), kind: 1, content: "while away \(step)")
    }
    let manyNotes = (0..<Int(random.int64(in: 11...20))).map { step in
      SyncPool.authors[1].sign(createdAt: World.epoch + 100 + Int64(step * 17), kind: 1, content: "while away \(step)")
    }
    var before: Set<RequestID> = []
    let world = try repeatable(seed: seed) {
      var world = World(
        seed: seed, relays: SyncPool.setups(table, relayCount: 2, seed: seed), signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: config)
      world.run(for: .minutes(1))
      world.syncInput(.background)
      world.broadcast(.background)
      for note in fewNotes { world.relayPublishes(note, on: quiet) }
      for note in manyNotes { world.relayPublishes(note, on: busy) }
      world.run(for: .minutes(10))
      before = world.syncRequestIDs
      world.broadcast(.foreground)
      world.syncInput(.foreground)
      world.run(for: .minutes(1))
      return world
    }
    #expect(world.resumeResults[quiet] == [.complete, .complete], "seed \(seed): \(world.resumeResults)")
    // Two pages of five: the second brought new events, so paging stops at its oldest and the rest is a gap.
    let fetched = manyNotes.map(\.createdAt).sorted(by: >)[8]
    let gap = (World.epoch + 1)...fetched
    #expect(world.resumeResults[busy] == [.complete, .gap(gap)], "seed \(seed)")
    let busyFetches = world.syncRecords.submitted.filter {
      $0.value == busy && !before.contains($0.key) && world.syncRecords.specs[$0.key]?.mode == .fetch
    }
    #expect(busyFetches.count == 2, "seed \(seed): the resume pages once more and stops")
    // The window up to the resume (virtual minute 11).
    let window = world.syncWindow.lowerBound...(World.epoch + 660)
    let gaps = try world.storedGaps(window)
    #expect(gaps.missing[SyncPool.keys[0]] == nil, "seed \(seed): no gap without more than a page")
    // The store shows the gap the resume reported, and the fetched top above it is covered.
    #expect(gaps.missing[SyncPool.keys[1]] == [gap], "seed \(seed): \(gaps.missing)")
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
  }
}
