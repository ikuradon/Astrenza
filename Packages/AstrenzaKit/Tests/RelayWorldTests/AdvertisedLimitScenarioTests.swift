import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import Testing

/// Advertised NIP-11 limits below 1 mean nothing (decision 0002, "Completeness").
struct AdvertisedLimitScenarioTests {
  @Test(arguments: WorldStore.all, Pool.seeds)
  func aMaxLimitOfZeroIsIgnored(store: WorldStore, seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    var config = FakeRelayConfig(url: Pool.url(0))
    config.maxLimit = Int(random.int64(in: -1...0))
    config.maxMessageLength = Int(random.int64(in: -1...0))
    let notes = Array(PagingScenarioTests.sparseNotes) + [PagingScenarioTests.oldCluster[0]]
    let filter = Filter(
      authors: [PagingScenarioTests.sparse.publicKey, PagingScenarioTests.busy.publicKey], kinds: [1])
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: notes)], store: try store.make())
    world.broadcast(.foreground)
    world.startPager(relay: config.url, filter: filter, until: World.epoch + 200, pageLimit: 3)
    world.run(for: .minutes(5))
    let reqs = world.wire(config.url, ">").filter { $0.hasPrefix("[\"REQ\"") }
    #expect(!reqs.contains { $0.contains("\"limit\":0") }, "seed \(seed): a REQ with limit 0")
    #expect(world.pagers.first?.status == .done, "seed \(seed): \(String(describing: world.pagers.first?.status))")
    #expect(try PagingScenarioTests.unfetched(world, relay: config.url, filter: filter) == 0, "seed \(seed)")
  }
}
