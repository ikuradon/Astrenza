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
  static func unfetched(_ world: World, relay: RelayURL, filter: Filter) -> Int {
    let held = world.fakes[relay]?.events.filter(filter.matches) ?? []
    return held.filter { !world.store.relays(seen: $0.id).contains(relay) }.count
  }

  @Test(arguments: Pool.seeds)
  func aPageSplitIntoSeveralREQsCompletesOnlyWithEveryEvent(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    var config = FakeRelayConfig(url: Pool.url(0))
    // Room for one author per REQ, not two: every page is split.
    config.maxMessageLength = 220
    config.sendsHints = random.int64(in: 0...1) == 1
    let busyCount = Int(random.int64(in: 12...30))
    let sparseCount = Int(random.int64(in: 1...3))
    let events = Array(Self.busyNotes.prefix(busyCount)) + Array(Self.sparseNotes.prefix(sparseCount))
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: events)])
    world.broadcast(.foreground)
    let relay = config.url
    world.startPager(
      relay: relay, filter: Self.filter, until: World.epoch + 4000, pageLimit: Int(random.int64(in: 2...6)))
    world.run(for: .minutes(10))
    let reqs = world.wire(relay, ">").filter { $0.hasPrefix("[\"REQ\"") }
    #expect(reqs.allSatisfy { $0.utf8.count <= 220 }, "seed \(seed): a REQ over max_message_length")
    #expect(world.pagers.first?.status == .done, "seed \(seed): \(String(describing: world.pagers.first?.status))")
    #expect(world.records.completed.count == 1, "seed \(seed): one completed range")
    #expect(Self.unfetched(world, relay: relay, filter: Self.filter) == 0, "seed \(seed): events missing")
    #expect(world.records.violations.isEmpty, "seed \(seed): \(world.records.violations)")
  }
}
