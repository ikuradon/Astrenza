import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// The query layer beside the home sync in the world loop (decision 0005, section 2): a query of a followed author's
/// older history runs on the home sync's relays (one-slot relays among them, a `max_limit` below the page, a silent
/// cap), with retention asked for while it pages. No claim covers an event the store lacks, retention never runs
/// while a range pages, and the query ends.
struct QueryScenarioTests {
  static let table = [0: [0], 1: [0, 1], 2: [1]]

  static func world(seed: UInt64, limited: Bool) -> World {
    let setups = SyncPool.setups(table, relayCount: 2, seed: seed) { index, config in
      guard limited else { return }
      if index == 0 { config.maxLimit = 20 } else { config.silentCap = 15 }
    }
    var world = World(seed: seed, relays: setups, signer: nil)
    world.broadcast(.foreground)
    world.startSync(SyncPool.setup(table), config: SyncPool.config)
    world.run(for: .seconds(30))
    return world
  }

  static func query(_ world: inout World, author: Int) throws {
    let relays = SyncPool.relays.prefix(2).map { $0 }
    let coverage = try ShapeCoverage.load(from: world.store, account: World.account, relays: relays)
    let spec = QuerySpec(
      authors: [SyncPool.keys[author]], kinds: SyncPool.config.kinds, since: World.epoch - 6 * 3600, pages: 3)
    world.syncInput(.query(.start(QueryID(1), spec, lists: [], coverage: coverage)))
  }

  static func ended(_ world: World) -> QueryEnd? {
    world.syncRecords.reports.lazy.compactMap { report -> QueryEnd? in
      if case .queryEnded(_, let end) = report { end } else { nil }
    }.first
  }

  @Test(arguments: [false, true], Pool.seeds)
  func aQueryBesideTheHomeSyncClaimsOnlyWhatIsStored(limited: Bool, seed: UInt64) throws {
    var world = Self.world(seed: seed, limited: limited)
    try Self.query(&world, author: 1)
    world.syncInput(.requestRetention)
    world.run(for: .minutes(2))
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    #expect(Self.ended(world) != nil, "seed \(seed): the query did not end")
    #expect(world.syncRecords.retentionRuns >= 1, "seed \(seed): retention never ran")
    let sync = try #require(world.sync)
    #expect(sync.queries.isEmpty, "seed \(seed): a query range still pages")
  }

  /// Without faults the query's relays answer in full: it completes, and its older history is covered on each relay
  /// that holds the author.
  @Test(arguments: Pool.seeds)
  func aQueryOfOlderHistoryCompletes(seed: UInt64) throws {
    var world = Self.world(seed: seed, limited: false)
    try Self.query(&world, author: 0)
    world.run(for: .minutes(2))
    #expect(Self.ended(world) == .complete, "seed \(seed)")
    let covered = try ShapeCoverage.load(from: world.store, account: World.account, relays: [SyncPool.relays[0]])
    let shape = Filter(authors: [SyncPool.keys[0]], kinds: SyncPool.config.kinds).shape
    let ranges = covered.covered(shape, author: SyncPool.keys[0], on: SyncPool.relays[0])
    #expect(ranges.contains { $0.lowerBound <= World.epoch - 6 * 3600 }, "seed \(seed): \(ranges)")
    #expect(try world.syncViolations().isEmpty, "seed \(seed)")
  }

  /// The machine runs a query before the home sync starts (the shell creates it first): the query reads relay lists
  /// alone, keeps on paging through the start, and neither it nor the home sync claims an event the store lacks.
  @Test(arguments: [false, true], Pool.seeds)
  func aQueryBeforeTheStartRunsThroughIt(limited: Bool, seed: UInt64) throws {
    let setups = SyncPool.setups(Self.table, relayCount: 2, seed: seed) { index, config in
      guard limited else { return }
      if index == 0 { config.maxLimit = 20 } else { config.silentCap = 15 }
    }
    var world = World(seed: seed, relays: setups, signer: nil)
    world.broadcast(.foreground)
    world.createSync(config: SyncPool.config)
    let lists = [
      SyncPool.authors[1].sign(
        createdAt: World.epoch - 7 * 86_400, kind: 10_002,
        tags: SyncPool.relays.prefix(2).map { ["r", $0.string, "write"] }, content: "")
    ]
    let spec = QuerySpec(
      authors: [SyncPool.keys[1]], kinds: SyncPool.config.kinds, since: World.epoch - 6 * 3600, pages: 3)
    world.syncInput(.query(.start(QueryID(1), spec, lists: lists, coverage: ShapeCoverage())))
    world.run(for: .seconds(1))
    world.startSync(SyncPool.setup(Self.table), config: SyncPool.config)
    world.run(for: .minutes(2))
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    #expect(Self.ended(world) != nil, "seed \(seed): the query did not end")
    if !limited { #expect(Self.ended(world) == .complete, "seed \(seed)") }
    let sync = try #require(world.sync)
    #expect(sync.account == World.account, "seed \(seed): the home sync did not start")
    #expect(sync.queries.isEmpty, "seed \(seed): a query range still pages")
  }
}
