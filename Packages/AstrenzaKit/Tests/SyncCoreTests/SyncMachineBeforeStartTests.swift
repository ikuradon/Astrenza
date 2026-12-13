import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The shell creates the sync machine before the home sync starts, so the app's lifecycle reaches it before `.start`.
struct SyncMachineBeforeStartTests {
  typealias Fix = SyncFixtures
  typealias Base = SyncMachineBackfillTests

  /// The app left and came back before the home sync started: the start is still the return whose backfill loads the
  /// day before it, not only the seconds since that earlier return.
  @Test func aReturnBeforeTheStartLeavesTheStartsBackfillItsWholeReach() {
    var driver = SyncDriver(config: Fix.config)
    driver.autoAnswer = false
    driver.unix = Fix.now - 600
    driver.send(.background)
    driver.unix = Fix.now - 300
    driver.send(.foreground)
    driver.unix = Fix.now
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(
      .start(
        Fix.setup([0: [Fix.relayA]], coverage: Base.coverage([(Fix.now - 10 * Base.hour)...(Fix.now - 8 * Base.hour)])))
    )
    let reach = Fix.now - Fix.config.backfillReach
    #expect(driver.machine.absences.map(\.floor) == [reach])
    #expect(driver.machine.lastReturn == Fix.now)
  }
}
