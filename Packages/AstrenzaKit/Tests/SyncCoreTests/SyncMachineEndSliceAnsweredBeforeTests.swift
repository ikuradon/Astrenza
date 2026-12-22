import AstrenzaCore
import NostrKit
import StoreCore
import Testing

@testable import SyncCore

/// A relay that cannot be asked or does not answer does not stop the end (decision 0002, "End slices"): not in a slice
/// loaded in an earlier run, whose posts are on the device, and not in every slice again.
struct SyncMachineEndSliceAnsweredBeforeTests {
  typealias Fix = SyncFixtures

  /// Authors 0 on relay A and 1 on relay B; relay A completed the first slice before.
  static func world() -> EndWorld {
    EndWorld(
      [0: [Fix.relayA], 1: [Fix.relayB]],
      covered: [.init(0, Fix.relayA, (EndWorld.lowest - 3600)...EndWorld.lowest)])
  }

  @Test func aDeadRelayDoesNotStopASliceAnotherCompletedBefore() throws {
    var world = Self.world()
    world.fail(Fix.relayB)
    let stepped = world.step()
    #expect(stepped?.outcome == .answered(holes: true, cut: false))
    // Relay B backs off now, and still does not hold up what relay A answers.
    let next = world.step()
    #expect(next?.outcome == .answered(holes: true, cut: false))
  }

  /// Each slice waits for its last relay, so one that never answers would hold up every slice until its time ran out.
  /// While another answers, the next slices leave it out for a while; alone, it is asked again at the next tap.
  @Test func aSilentRelayIsLeftOutOfTheNextSlices() throws {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]])
    world.driver.failAfter[Fix.relayB] = (fetches: world.driver.answered[Fix.relayB, default: 0], end: .timedOut)
    #expect(world.step()?.outcome == .answered(holes: true, cut: false))
    let sent = world.driver.commands.count
    #expect(world.step()?.outcome == .answered(holes: true, cut: false))
    #expect(!world.fetches(to: Fix.relayA, after: sent).isEmpty)
    #expect(world.fetches(to: Fix.relayB, after: sent).isEmpty, "the silent relay held up the next slice too")
    world.advance(31)
    let later = world.driver.commands.count
    world.step()
    #expect(!world.fetches(to: Fix.relayB, after: later).isEmpty)

    var alone = EndWorld([1: [Fix.relayB]])
    alone.driver.failAfter[Fix.relayB] = (fetches: alone.driver.answered[Fix.relayB, default: 0], end: .timedOut)
    #expect(alone.step()?.outcome == .failed(.stalled(.silent)))
    #expect(alone.step(tapped: true)?.outcome == .failed(.stalled(.silent)))
  }

  /// The transport reports a silent relay only later: until then the slice waits for it, at most fifteen seconds, and
  /// the next one goes on without it.
  @Test func aRelayThatNeverAnswersHoldsOneSliceForFifteenSeconds() throws {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]])
    world.driver.autoAnswer = false
    #expect(world.step() == nil)
    while let (id, _) = world.driver.pending.first(where: { $0.value.relay == Fix.relayA }) { world.driver.answer(id) }
    world.advance(14)
    SyncMachineEndSliceRuleTests.fireDue(&world)
    #expect(world.take(1) == nil)
    world.advance(1)
    SyncMachineEndSliceRuleTests.fireDue(&world)
    #expect(world.take(1)?.outcome == .answered(holes: true, cut: true))

    world.driver.autoAnswer = true
    let sent = world.driver.commands.count
    #expect(world.step()?.outcome == .answered(holes: true, cut: false))
    #expect(!world.fetches(to: Fix.relayA, after: sent).isEmpty)
    #expect(world.fetches(to: Fix.relayB, after: sent).isEmpty, "the next slice waits for the silent relay again")
  }

  @Test func offlineASliceHalfTheRelaysCompletedBeforeIsReadFromTheStore() throws {
    var world = Self.world()
    world.driver.send(.networkPath(available: false))
    let first = world.step()
    #expect(first?.outcome == .answered(holes: true, cut: false))
    #expect(first?.sent == false)
    let second = world.step()
    #expect(second?.outcome == .waiting(.offline), "nothing below was loaded before")
  }
}
