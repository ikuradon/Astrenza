import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import StoreCore
import Testing

/// Seeded paging scenarios in the world loop: completeness when a page is split into several REQs, and the cases a
/// boundary second must stay partial.
struct PagingScenarioTests {
  static let busy = TestSigner(label: "world-busy-author")
  static let sparse = TestSigner(label: "world-sparse-author")
  /// The busy author posts every minute through the last hour; the sparse one a few times long before.
  static let busyNotes = (0..<30).map { step in
    busy.sign(createdAt: World.epoch + 3600 - Int64(step * 60), kind: 1, content: "busy note \(step)")
  }
  static let sparseNotes = (0..<3).map { step in
    sparse.sign(createdAt: World.epoch + 100 - Int64(step * 7), kind: 1, content: "sparse note \(step)")
  }
  static let filter = Filter(authors: [busy.publicKey, sparse.publicKey], kinds: [1])

  /// Every event the relay holds that matches the filter reached the store from that relay.
  static func unfetched(_ world: World, relay: RelayURL, filter: Filter) throws -> Int {
    let held = world.fakes[relay]?.events.filter(filter.matches) ?? []
    return try held.filter { !(try world.store.relays(seen: $0.id).contains(relay)) }.count
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func aPageSplitIntoSeveralREQsCompletesOnlyWithEveryEvent(store: WorldStore, seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    var config = FakeRelayConfig(url: Pool.url(0))
    // Room for one author per REQ, not two: every page is split.
    config.maxMessageLength = 220
    config.sendsHints = random.int64(in: 0...1) == 1
    let busyCount = Int(random.int64(in: 12...30))
    let sparseCount = Int(random.int64(in: 1...3))
    let events = Array(Self.busyNotes.prefix(busyCount)) + Array(Self.sparseNotes.prefix(sparseCount))
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: events)], store: try store.make())
    world.broadcast(.foreground)
    let relay = config.url
    world.startPager(
      relay: relay, filter: Self.filter, until: World.epoch + 4000, pageLimit: Int(random.int64(in: 2...6)))
    world.run(for: .minutes(10))
    let reqs = world.wire(relay, ">").filter { $0.hasPrefix("[\"REQ\"") }
    #expect(reqs.allSatisfy { $0.utf8.count <= 220 }, "seed \(seed): a REQ over max_message_length")
    #expect(world.pagers.first?.status == .done, "seed \(seed): \(String(describing: world.pagers.first?.status))")
    #expect(world.records.completed.count == 1, "seed \(seed): one completed range")
    #expect(try Self.unfetched(world, relay: relay, filter: Self.filter) == 0, "seed \(seed): events missing")
    #expect(world.records.violations.isEmpty, "seed \(seed): \(world.records.violations)")
  }

  static func status(_ world: World) -> PagerStatus? { world.pagers.first?.status }

  @Test(arguments: Pool.seeds)
  func anUnreachableRelayEndsStalledInBoundedTime(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    let config = FakeRelayConfig(url: Pool.url(0))
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: Pool.subset(&random))])
    world.setUnreachable(true, relay: config.url)
    world.broadcast(.foreground)
    world.startPager(relay: config.url, filter: Pool.notesFilter, until: Pool.newest + 10, pageLimit: 5)
    world.run(for: .minutes(1))
    #expect(Self.status(world) == .stalled(.unreachable), "seed \(seed): \(String(describing: Self.status(world)))")
    #expect(world.records.completed.isEmpty)
  }

  @Test(arguments: Pool.seeds)
  func aRelayClosedForGoodStallsLaterPagersAtOnce(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    let config = FakeRelayConfig(url: Pool.url(0))
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: Pool.subset(&random))])
    world.broadcast(.foreground)
    world.run(for: .seconds(random.int64(in: 1...5)))
    world.relayDrops(config.url, code: 4000)
    world.run(for: .seconds(1))
    world.startPager(relay: config.url, filter: Pool.notesFilter, until: Pool.newest + 10, pageLimit: 5)
    world.drain()
    #expect(Self.status(world) == .stalled(.unreachable), "seed \(seed): \(String(describing: Self.status(world)))")
    #expect(!world.wire(config.url, ">").contains { $0.hasPrefix("[\"REQ\"") })
  }

  @Test(arguments: Pool.seeds)
  func anUnansweredAuthPromptStallsThePager(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    var config = FakeRelayConfig(url: Pool.url(0))
    config.authRequiredForReads = true
    config.challengeOnConnect = random.int64(in: 0...1) == 1
    let setup = WorldRelaySetup(
      config: config, events: Pool.subset(&random), auth: AuthContext(isOwnRelay: false, hasSigner: true))
    var world = World(seed: seed, relays: [setup])
    world.broadcast(.foreground)
    world.startPager(relay: config.url, filter: Pool.notesFilter, until: Pool.newest + 10, pageLimit: 5)
    world.run(for: .minutes(5))
    #expect(world.records.askedUser == [config.url])
    #expect(Self.status(world) == .stalled(.auth), "seed \(seed): \(String(describing: Self.status(world)))")
    #expect(world.records.completed.isEmpty)
  }

  /// Four notes of the busy author in one second, older than everything else it posted.
  static let oldCluster = (0..<4).map { copy in
    busy.sign(createdAt: World.epoch + 10, kind: 1, content: "old cluster \(copy)")
  }

  @Test(arguments: Pool.seeds)
  func aMaxLimitBelowThePageLimitKeepsAFullSecondPartial(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    var config = FakeRelayConfig(url: Pool.url(0))
    config.maxLimit = 3
    config.sendsHints = random.int64(in: 0...1) == 1
    let author = Pool.authors[Int(random.int64(in: 0...3))]
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: Pool.notes)])
    world.broadcast(.foreground)
    let filter = Filter(authors: [author.publicKey], kinds: [1])
    world.startPager(
      relay: config.url, filter: filter, until: Pool.newest + 10, pageLimit: Int(random.int64(in: 4...10)))
    world.run(for: .minutes(10))
    #expect(world.records.completed.isEmpty, "seed \(seed): the five-note second completed")
    let status = Self.status(world)
    #expect(
      { if case .stalled(.saturatedSecond) = status { true } else { false } }(),
      "seed \(seed): \(String(describing: status))")
    #expect(world.pagers.first?.pieces.allSatisfy { $0.requestLimit == 3 } == true)
  }

  @Test(arguments: Pool.seeds)
  func resumingDownToACutSecondAtSinceStaysPartial(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    var config = FakeRelayConfig(url: Pool.url(0))
    config.silentCap = Int(random.int64(in: 2...4))
    let events =
      Array(Self.busyNotes.prefix(Int(random.int64(in: 5...30)))) + Self.oldCluster
      + [Self.busy.sign(createdAt: World.epoch + 5, kind: 1, content: "older than the cluster")]
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: events)])
    world.broadcast(.foreground)
    // Earlier coverage ends at the cluster second: this range resumes down to it.
    var filter = Filter(authors: [Self.busy.publicKey], kinds: [1])
    filter.since = World.epoch + 10
    world.startPager(relay: config.url, filter: filter, until: World.epoch + 4000, pageLimit: 10)
    world.run(for: .minutes(10))
    #expect(world.records.completed.isEmpty, "seed \(seed): a cut second at since completed")
    #expect(Self.status(world) == .stalled(.saturatedSecond(World.epoch + 10)), "seed \(seed)")
  }

  @Test(arguments: Pool.seeds)
  func aCapShownEarlierCatchesACutSecondThatIsTheOldestHistory(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    var config = FakeRelayConfig(url: Pool.url(0))
    config.silentCap = 2
    let events = Array(Self.busyNotes.prefix(Int(random.int64(in: 10...30)))) + Self.oldCluster
    func world(proveTheCapFirst: Bool) -> World {
      var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: events)])
      world.broadcast(.foreground)
      let filter = Filter(authors: [Self.busy.publicKey], kinds: [1])
      if proveTheCapFirst {
        // Two ranges over the newer notes show the relay returns 2 where 5 were asked for (one proof seeds nothing).
        for _ in 0..<ObservedPageCaps.proofsNeeded {
          var newer = filter
          newer.since = World.epoch + 2500
          world.startPager(relay: config.url, filter: newer, until: World.epoch + 4000, pageLimit: 5)
          world.run(for: .minutes(5))
        }
      }
      // The second range holds only the cluster, the oldest history the relay has.
      world.startPager(relay: config.url, filter: filter, until: World.epoch + 100, pageLimit: 5)
      world.run(for: .minutes(5))
      return world
    }
    let seeded = world(proveTheCapFirst: true)
    #expect(seeded.pageCaps.cap(relay: config.url, now: seeded.clock.now) == 2)
    #expect(seeded.pagers.last?.status == .stalled(.saturatedSecond(World.epoch + 10)), "seed \(seed)")
    #expect(!seeded.records.completed.contains { $0.until == World.epoch + 100 })
    // Without the earlier proof this is the known limit decision 0002 records: the range completes.
    let unseeded = world(proveTheCapFirst: false)
    #expect(unseeded.pagers.last?.status == .done, "seed \(seed)")
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func relayLimitsLearnedAfterAPagerStartsNeverCompleteItEarly(store: WorldStore, seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    let events = Array(Self.busyNotes.prefix(Int(random.int64(in: 12...30)))) + Array(Self.sparseNotes.prefix(1))
    let late: RelayInformation =
      random.int64(in: 0...1) == 1 ? RelayInformation(maxMessageLength: 180) : RelayInformation(maxLimit: 2)
    var config = FakeRelayConfig(url: Pool.url(0))
    config.maxMessageLength = late.maxMessageLength
    config.maxLimit = late.maxLimit
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: events)], store: try store.make())
    // The session starts without the relay's NIP-11 limits; they arrive just after the pager is planned.
    world.input(.information(RelayInformation()), to: config.url)
    world.broadcast(.foreground)
    world.startPager(relay: config.url, filter: Self.filter, until: World.epoch + 4000, pageLimit: 5)
    world.input(.information(late), to: config.url)
    world.run(for: .minutes(10))
    for interval in world.records.completed {
      #expect(
        try Self.unfetched(world, relay: config.url, filter: Self.filter) == 0, "seed \(seed): \(interval) early")
    }
    #expect(Self.status(world) != .done, "seed \(seed): planned with other limits, yet done")
  }
}
