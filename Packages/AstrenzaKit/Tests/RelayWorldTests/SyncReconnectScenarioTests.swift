import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// Outbox relays are lazy: a session reconnects only while something is queued there. The live stream is that demand,
/// so a relay that loses its connection must keep it queued and reconnect (review r2 R1). Seeds 1-20, both stores;
/// every run checks the sync invariants and that the same seed gives the same log.
struct SyncReconnectScenarioTests {
  static let table = [0: [0], 1: [1]]
  static let note = SyncPool.authors[0].sign(createdAt: World.epoch + 600, kind: 1, content: "after the outage")

  static func opens(_ world: World, _ relay: RelayURL) -> Int {
    world.records.log.filter { $0.hasSuffix(" \(relay.string) opened") }.count
  }

  /// The relay is open again with its live stream, which delivered a note published after it came back.
  static func reconnected(_ world: World, _ relay: RelayURL, opens: Int, seed: UInt64) throws {
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    #expect(Self.opens(world, relay) >= opens, "seed \(seed): \(Self.opens(world, relay)) opens")
    #expect(sync.statuses[relay]?.link == .open, "seed \(seed): \(String(describing: sync.statuses[relay]?.link))")
    #expect(sync.relays[relay]?.live != nil, "seed \(seed): no live stream")
    #expect(try world.store.event(id: note.id) != nil, "seed \(seed): the later note was not delivered")
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func aSyncedRelayThatDropsReconnectsAndKeepsDelivering(store: WorldStore, seed: UInt64) throws {
    let relay = SyncPool.relays[0]
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(Self.table, relayCount: 2, seed: seed)
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(Self.table), config: SyncPool.config)
      world.run(for: .minutes(2))
      world.relayDrops(relay)
      world.run(for: .minutes(8))
      world.relayPublishes(Self.note, on: relay)
      world.run(for: .minutes(2))
      return world
    }
    try Self.reconnected(world, relay, opens: 2, seed: seed)
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func aOneSlotRelayWithItsStreamHeldBackReconnectsAfterAnOutage(store: WorldStore, seed: UInt64) throws {
    let relay = SyncPool.relays[0]
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(Self.table, relayCount: 2, seed: seed) { index, config in
        config.maxSubscriptions = index == 0 ? 1 : 10
      }
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.setUnreachable(true, relay: relay)
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(Self.table), config: SyncPool.config)
      world.run(for: .seconds(20))
      world.setUnreachable(false, relay: relay)
      world.run(for: .minutes(8))
      world.relayPublishes(Self.note, on: relay)
      world.run(for: .minutes(2))
      return world
    }
    try Self.reconnected(world, relay, opens: 1, seed: seed)
    #expect(
      world.resumeResults[relay]?.last == .complete, "seed \(seed): \(String(describing: world.resumeResults[relay]))")
    let gaps = try world.storedGaps(world.syncWindow)
    #expect(gaps.missing.isEmpty, "seed \(seed): \(gaps.missing.keys.count) authors with gaps")
  }

  /// A commute: five times a minute the path goes for three seconds. A relay gets five connections and one more a
  /// minute, and once the network is steady Home is read from all of them.
  @Test(arguments: Pool.seeds)
  func aNetworkThatBreaksFiveTimesAMinuteDoesNotTireTheRelays(seed: UInt64) throws {
    let world = try repeatable(seed: seed) {
      var world = Commute.world(seed: seed)
      world.startSync(Commute.setup, config: SyncPool.config)
      for _ in 0..<50 {
        world.run(for: .seconds(9))
        world.setPath(available: false)
        world.run(for: .seconds(3))
        world.setPath(available: true)
      }
      return world
    }
    var later = world
    for relay in Commute.relays { #expect(Commute.opens(world, relay) <= 15, "seed \(seed): \(relay)") }
    later.run(for: .seconds(70))
    let problems = try later.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(later.sync)
    #expect(sync.degraded.isEmpty && sync.refusing.isEmpty, "seed \(seed)")
    for relay in Commute.relays { #expect(sync.relays[relay]?.live != nil && sync.statuses[relay]?.link == .open) }
    #expect(try later.storedGaps(later.syncWindow).missing.isEmpty, "seed \(seed)")
  }
}
