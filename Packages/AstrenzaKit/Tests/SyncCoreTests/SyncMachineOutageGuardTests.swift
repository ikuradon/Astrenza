import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// When failures are our own network's (decision 0002, "Transport"), judged over the current relays only (review r2):
/// relays in the plan or degraded, never while a relay of the plan is open.
struct SyncMachineOutageGuardTests {
  typealias Fix = SyncFixtures
  typealias Inputs = SyncMachinePlannerInputTests
  static let relayD = Inputs.relayD
  static let relayE = Inputs.relayE

  static func failing(_ failures: Int) -> RelayStatus { Inputs.failing(failures) }

  static func driver(_ table: [Int: [RelayURL]]) -> SyncDriver {
    var driver = SyncDriver(config: Inputs.degradeConfig)
    driver.autoAnswer = false
    driver.send(.start(Fix.setup(table)))
    return driver
  }

  /// Every relay of the plan fails; relays outside it (sessions closed or never read) last reported healthy.
  @Test func healthyRelaysOutsideThePlanDoNotMakeAnOutageTheRelaysFault() {
    var driver = Self.driver([0: [Fix.relayA], 1: [Fix.relayB], 2: [Fix.relayC]])
    #expect(driver.machine.plan.relays == [Fix.relayA, Fix.relayB, Fix.relayC])
    for relay in ["wss://sync-x.example", "wss://sync-y.example", "wss://sync-z.example"] {
      driver.send(.relayStatus(RelayURL(relay), SyncDriver.status(.open)))
    }
    for failures in 1...6 {
      for relay in [Fix.relayA, Fix.relayB, Fix.relayC] { driver.send(.relayStatus(relay, Self.failing(failures))) }
    }
    #expect(driver.machine.degraded.isEmpty)
    #expect(driver.machine.plan.relays == [Fix.relayA, Fix.relayB, Fix.relayC])
  }

  @Test func twoDeadRelaysAreDegradedWhileAThirdIsOpen() {
    var driver = Self.driver([0: [Fix.relayA, Self.relayD], 1: [Fix.relayB, Self.relayE], 2: [Fix.relayC]])
    driver.send(.relayStatus(Fix.relayC, SyncDriver.status(.open)))
    for failures in 1...6 {
      for relay in [Fix.relayA, Fix.relayB] { driver.send(.relayStatus(relay, Self.failing(failures))) }
    }
    #expect(Set(driver.machine.degraded.keys) == [Fix.relayA, Fix.relayB])
    driver.send(.timer(.replan))
    #expect(Set(driver.machine.plan.relays) == [Fix.relayC, Self.relayD, Self.relayE])
  }

  /// The shell closes the session of a relay degraded out of the plan: its failing status stays. When the plan's one
  /// relay fails as well, the two failing statuses read as the app's own network and the degradation is lifted; with
  /// the degraded relay's status gone, one status alone never would.
  @Test func aDegradedRelaysStatusOutlivesItsSessionForTheOutageGuard() {
    var driver = Self.driver([0: [Fix.relayA, Fix.relayC]])
    driver.send(.relayStatus(Fix.relayC, SyncDriver.status(.open)))
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    driver.send(.timer(.replan))
    #expect(driver.machine.degraded.keys.sorted() == [Fix.relayA])
    #expect(driver.machine.plan.relays == [Fix.relayC])
    #expect(driver.send(.sessionClosed(Fix.relayA)).isEmpty)
    #expect(driver.machine.statuses[Fix.relayA]?.failures == 4)
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayC, Self.failing(failures))) }
    #expect(driver.machine.degraded.isEmpty)
    driver.send(.timer(.replan))
    #expect(driver.machine.plan.relays.contains(Fix.relayA))
  }

  /// A was degraded long ago and its session closed: its old failing status must not hide that B is dead now.
  @Test func aSecondDeadRelayIsDegradedWhileAnotherRelayOfThePlanIsOpen() {
    var driver = Self.driver([0: [Fix.relayA, Fix.relayC], 1: [Fix.relayB, Self.relayD], 2: [Self.relayE]])
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    driver.send(.timer(.replan))
    driver.send(.relayStatus(Fix.relayC, SyncDriver.status(.open)))
    #expect(driver.machine.degraded.keys.sorted() == [Fix.relayA])
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayB, Self.failing(failures))) }
    #expect(Set(driver.machine.degraded.keys) == [Fix.relayA, Fix.relayB])
    driver.send(.timer(.replan))
    #expect(Set(driver.machine.plan.relays) == [Fix.relayC, Self.relayD, Self.relayE])
  }

  /// Dead sockets are noticed one at a time: the first relays look like the relays' fault and are degraded; once no
  /// relay of the plan is open and most current relays fail, they are candidates again, in one replan.
  @Test func degradationsMadeBeforeAnOutageShowsAreLiftedInOneReplan() {
    var driver = Self.driver([0: [Fix.relayA, Fix.relayC], 1: [Fix.relayB, Self.relayD], 2: [Self.relayE]])
    for relay in [Fix.relayA, Fix.relayB, Self.relayE] { driver.send(.relayStatus(relay, SyncDriver.status(.open))) }
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    driver.send(.timer(.replan))
    driver.send(.relayStatus(Fix.relayC, Self.failing(1)))
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayB, Self.failing(failures))) }
    driver.send(.timer(.replan))
    driver.send(.relayStatus(Self.relayD, Self.failing(1)))
    #expect(Set(driver.machine.degraded.keys) == [Fix.relayA, Fix.relayB])
    #expect(Set(driver.machine.plan.relays) == [Fix.relayC, Self.relayD, Self.relayE])
    // The last open relay of the plan drops too.
    let commands = driver.send(.relayStatus(Self.relayE, Self.failing(1)))
    #expect(driver.machine.degraded.isEmpty)
    #expect(
      commands.contains(.cancelTimer(.degraded(Fix.relayA))) && commands.contains(.cancelTimer(.degraded(Fix.relayB))))
    #expect(Inputs.planned(commands).count == 1, "one replan")
    #expect(Set(driver.machine.plan.relays) == [Fix.relayA, Fix.relayB, Self.relayE])
    // Failing on while the outage lasts degrades nothing.
    for failures in 5...8 {
      for relay in [Fix.relayA, Fix.relayB] { driver.send(.relayStatus(relay, Self.failing(failures))) }
    }
    #expect(driver.machine.degraded.isEmpty)
  }

  /// Every relay of the plan fails at once, then all but one come back (review r2 R2-2: the pool's outage state would
  /// stay on here): the one still dead is the relay's fault and is degraded.
  @Test func aRelayStillDeadAfterAnOutageEndsIsDegraded() {
    var driver = Self.driver([0: [Fix.relayA, Fix.relayC], 1: [Fix.relayB, Self.relayD], 2: [Self.relayE]])
    for failures in 1...6 {
      for relay in [Fix.relayA, Fix.relayB, Self.relayE] { driver.send(.relayStatus(relay, Self.failing(failures))) }
    }
    #expect(driver.machine.degraded.isEmpty, "our network")
    for relay in [Fix.relayB, Self.relayE] { driver.send(.relayStatus(relay, SyncDriver.status(.open))) }
    // The six failures of the outage were ours: four more are needed.
    for failures in 7...9 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    #expect(driver.machine.degraded.isEmpty)
    driver.send(.relayStatus(Fix.relayA, Self.failing(10)))
    #expect(driver.machine.degraded.keys.sorted() == [Fix.relayA])
    driver.send(.timer(.replan))
    #expect(Set(driver.machine.plan.relays) == [Fix.relayB, Fix.relayC, Self.relayE])
  }
}

/// Relays that answer after the others once an outage ends: the failures counted during the outage were ours, so each
/// count starts afresh once the guard held (and after every other lift).
struct SyncMachineFreshCountTests {
  typealias Fix = SyncFixtures
  typealias Inputs = SyncMachinePlannerInputTests

  @Test func aRelayThatAnswersLaterThanTheOthersIsNotDegradedForTheOutage() {
    var driver = SyncMachineOutageGuardTests.driver([0: [Fix.relayA, Fix.relayC], 1: [Fix.relayB], 2: [Inputs.relayE]])
    for failures in 1...6 {
      for relay in [Fix.relayA, Fix.relayB, Inputs.relayE] {
        driver.send(.relayStatus(relay, Inputs.failing(failures)))
      }
    }
    #expect(driver.machine.degraded.isEmpty, "our network")
    // The path to E and B comes back first; A's next attempt, started during the outage, fails just after.
    driver.send(.relayStatus(Inputs.relayE, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayA, Inputs.failing(7)))
    #expect(driver.machine.degraded.isEmpty)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    #expect(driver.machine.degraded.isEmpty)
  }

  @Test(arguments: [SyncInput.networkPath(available: true), .foreground, .resume])
  func aRecoveryStartsTheCountsAfresh(_ recovery: SyncInput) {
    var driver = Inputs.degradeDriver()
    for failures in 1...3 { driver.send(.relayStatus(Fix.relayA, Inputs.failing(failures))) }
    switch recovery {
    case .networkPath: driver.send(.networkPath(available: false))
    case .foreground: driver.send(.background)
    default: break
    }
    driver.send(recovery)
    driver.send(.relayStatus(Fix.relayA, Inputs.failing(4)))
    #expect(driver.machine.degraded.isEmpty, "\(recovery)")
    for failures in 5...7 { driver.send(.relayStatus(Fix.relayA, Inputs.failing(failures))) }
    #expect(driver.machine.degraded.keys.sorted() == [Fix.relayA], "\(recovery)")
  }

  /// A count that went down (a healthy connection, or a new session) is no longer measured from the old start.
  @Test func aResetCountIsMeasuredFromZero() {
    var driver = Inputs.degradeDriver()
    for failures in 1...3 { driver.send(.relayStatus(Fix.relayA, Inputs.failing(failures))) }
    driver.send(.resume)
    driver.send(.relayStatus(Fix.relayA, Inputs.failing(0)))
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayA, Inputs.failing(failures))) }
    #expect(driver.machine.degraded.keys.sorted() == [Fix.relayA])
  }
}

/// A plan of one relay: the outage guard needs two current relays to compare, so it cannot tell a short
/// outage from a dead relay; degrading the relay would empty the plan for the whole cooldown. It is never degraded.
struct SyncMachineLoneRelayTests {
  typealias Fix = SyncFixtures
  typealias Inputs = SyncMachinePlannerInputTests

  @Test func theRelayOfAOneRelayPlanIsNeverDegraded() {
    var driver = SyncDriver(config: Inputs.degradeConfig)
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayA]])))
    #expect(driver.machine.plan.relays == [Fix.relayA])
    var commands: [SyncCommand] = []
    for failures in 1...8 { commands += driver.send(.relayStatus(Fix.relayA, Inputs.failing(failures))) }
    #expect(driver.machine.degraded.isEmpty)
    #expect(Inputs.scheduled(commands, .replan).isEmpty)
    #expect(driver.machine.plan.relays == [Fix.relayA])
    #expect(driver.machine.plan.unrouted.isEmpty)
  }

  /// Own-relays mode with a single read relay: the same.
  @Test func theOnlyOwnReadRelayIsNeverDegraded() {
    var config = Inputs.degradeConfig
    config.mode = .ownRelays
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    var setup = Fix.setup([0: [Fix.relayA, Fix.relayB], 1: [Fix.relayB]])
    setup.ownReadRelays = [Fix.relayA]
    driver.send(.start(setup))
    #expect(driver.machine.plan.relays == [Fix.relayA])
    for failures in 1...8 { driver.send(.relayStatus(Fix.relayA, Inputs.failing(failures))) }
    #expect(driver.machine.degraded.isEmpty)
    #expect(driver.machine.plan.relays == [Fix.relayA])
  }
}
