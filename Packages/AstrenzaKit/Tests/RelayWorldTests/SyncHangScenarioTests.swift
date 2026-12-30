import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import SyncCore
import Testing

/// Attempts and sockets through which nothing comes, and nobody says so (decision 0002, "Transport"): Home reads on
/// from the relays that answer. Seeds 1-20, each run twice.
struct SyncHangScenarioTests {
  /// The four asked first have the most people, and hang.
  @Test(arguments: Pool.seeds)
  func relaysThatHangDoNotHoldUpTheOthers(seed: UInt64) throws {
    let hanging = Set(Commute.relays[..<4])
    var world = try repeatable(seed: seed) {
      var world = Commute.world(seed: seed) { index, setup in setup.hangs = index < 4 }
      world.startSync(Commute.setup, config: SyncPool.config)
      world.run(for: .seconds(9))
      return world
    }
    let times = Commute.answered(world, after: .zero)
    #expect(Set(times.keys) == Set(Commute.relays).subtracting(hanging), "seed \(seed)")
    #expect(times.values.min().map { $0 <= .seconds(4) } == true, "seed \(seed): \(times)")
    #expect(times.values.allSatisfy { $0 <= .seconds(6) }, "seed \(seed): \(times)")
    // They take a place again when they open.
    for relay in hanging { world.setHanging(false, relay: relay) }
    world.run(for: .seconds(20))
    #expect(Commute.answered(world, after: .zero).count == Commute.relays.count, "seed \(seed)")
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    #expect(try world.storedGaps(world.syncWindow).missing.isEmpty, "seed \(seed)")
  }

  /// A question finds the dead socket out. A relay that answers no question and still says something is only slow, and
  /// one that says nothing but answers a ping is too.
  @Test(arguments: Pool.seeds)
  func onlyASocketThroughWhichNothingComesIsReplaced(seed: UInt64) throws {
    let (dead, slow, mute) = (Commute.relays[0], Commute.relays[1], Commute.relays[2])
    let world = try repeatable(seed: seed) {
      var world = Commute.world(seed: seed) { index, setup in
        setup.config.neverAnswer = index == 1 || index == 2
        if index == 1 { setup.config.unrelatedNoticeEvery = 1 }
      }
      world.startSync(Commute.setup, config: SyncPool.config)
      world.run(for: .seconds(20))
      world.socketDies(dead)
      world.syncInput(.resume)
      world.run(for: .seconds(60))
      return world
    }
    #expect(Commute.opens(world, dead) == 2, "seed \(seed)")
    #expect(Commute.opens(world, slow) == 1 && Commute.opens(world, mute) == 1, "seed \(seed)")
    #expect(Commute.answered(world, after: .seconds(20))[dead].map { $0 <= .seconds(25) } == true, "seed \(seed)")
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
  }
}
