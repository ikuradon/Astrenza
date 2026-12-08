import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The planner inputs the sync machine keeps (owner decisions 2026-12-08): the open relays for stickiness.
struct SyncMachinePlannerInputTests {
  typealias Fix = SyncFixtures

  static var oneRelayConfig: SyncConfig {
    var config = Fix.config
    config.budget.relays = 1
    config.budget.redundancy = 1
    return config
  }

  @Test func aReplanKeepsARelayThatIsOpenWhenTheGainTies() {
    var driver = SyncDriver(config: Self.oneRelayConfig)
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA, Fix.relayB]])))
    #expect(driver.machine.plan.relays == [Fix.relayA], "nothing open: by URL")
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    // Any replan now prefers the open relay: here one for a relay no author is read from.
    driver.send(.routeCannotServe(Fix.relayC, reason: "paid"))
    #expect(driver.machine.plan.relays == [Fix.relayB])
  }
}
