import AstrenzaCore
import NostrKit
import StoreCore
import Testing

@testable import SyncCore

/// A slice loaded in an earlier run (decision 0002, "End slices"): its posts are on the device, so a relay that cannot
/// be asked now does not stop the end there.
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
