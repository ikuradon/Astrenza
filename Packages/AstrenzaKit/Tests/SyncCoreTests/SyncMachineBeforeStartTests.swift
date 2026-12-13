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

  /// A session the shell closed leaves no status behind, before the start and after it, unless the home sync reads
  /// the relay (the shell replaces such a session): a plan or a query's relay pick would count the relay as open.
  @Test func aClosedSessionLeavesNoStatusUnlessTheHomeSyncReadsTheRelay() {
    var driver = SyncDriver(config: Fix.config)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayC, SyncDriver.status(.open)))
    #expect(driver.send(.sessionClosed(Fix.relayA)).isEmpty)
    #expect(driver.machine.statuses[Fix.relayA] == nil)
    driver.send(.start(Fix.setup([0: [Fix.relayC]])))
    #expect(driver.machine.plan.relays == [Fix.relayC])
    #expect(driver.send(.sessionClosed(Fix.relayC)).isEmpty)
    #expect(driver.machine.statuses[Fix.relayC]?.link == .open, "a replaced session's status went")
  }

  /// A relay that cannot serve the account, or can again, before the start publishes no plan: the app shows a plan
  /// only once the home sync started.
  @Test func aRelayThatCannotServeBeforeTheStartPublishesNoPlan() {
    var driver = SyncDriver(config: Fix.config)
    let planned = { (commands: [SyncCommand]) in
      commands.contains { if case .report(.planned) = $0 { true } else { false } }
    }
    #expect(!planned(driver.send(.routeCannotServe(Fix.relayA, reason: "auth-required"))))
    #expect(!planned(driver.send(.routeUsable(Fix.relayA))))
    #expect(driver.machine.plan.relays.isEmpty)
    #expect(planned(driver.send(.start(Fix.setup([0: [Fix.relayA]])))))
  }
}
