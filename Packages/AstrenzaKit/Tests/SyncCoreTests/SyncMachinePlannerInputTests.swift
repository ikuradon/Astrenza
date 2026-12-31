import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The planner inputs the sync machine keeps (owner decisions 2026-12-08): the open relays for stickiness, and relays
/// degraded by repeated connection failures with their cooldown and the batched replan.
struct SyncMachinePlannerInputTests {
  typealias Fix = SyncFixtures

  static var oneRelayConfig: SyncConfig {
    var config = Fix.config
    config.budget.isLimited = true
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

  static let relayD = RelayURL("wss://sync-d.example")
  static let relayE = RelayURL("wss://sync-e.example")

  static func failing(_ failures: Int) -> RelayStatus {
    var status = SyncDriver.status(.waiting)
    status.failures = failures
    return status
  }

  static var degradeConfig: SyncConfig {
    var config = Fix.config
    config.budget.isLimited = true
    config.budget.relays = 3
    config.budget.redundancy = 1
    return config
  }

  static func planned(_ commands: [SyncCommand]) -> [OutboxPlan] {
    commands.compactMap { if case .report(.planned(let plan)) = $0 { plan } else { nil } }
  }

  static func scheduled(_ commands: [SyncCommand], _ timer: SyncTimer) -> [Instant] {
    commands.compactMap { if case .scheduleTimer(timer, let at) = $0 { at } else { nil } }
  }

  /// Authors 0 and 1 read from A and B; C and D are their other relays. Author 2 reads from E, which is open: while a
  /// relay of the plan is open, failing relays are the relays' fault, not our network's.
  static func degradeDriver() -> SyncDriver {
    var driver = SyncDriver(config: degradeConfig)
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA, Fix.relayC], 1: [Fix.relayB, relayD], 2: [relayE]])))
    #expect(Set(driver.machine.plan.relays) == [Fix.relayA, Fix.relayB, relayE])
    driver.send(.relayStatus(relayE, SyncDriver.status(.open)))
    return driver
  }

  /// Degrades A and B (four failures each) and runs the batched replan.
  static func degradeBoth(_ driver: inout SyncDriver) {
    for relay in [Fix.relayA, Fix.relayB] {
      for failures in 1...4 { driver.send(.relayStatus(relay, failing(failures))) }
    }
    driver.send(.timer(.replan))
    #expect(Set(driver.machine.degraded.keys) == [Fix.relayA, Fix.relayB])
    #expect(Set(driver.machine.plan.relays) == [Fix.relayC, relayD, relayE])
  }

  // MARK: - Review r1 F1: short trouble on our side must not empty the plan

  @Test func aRelayThatOpensIsNoLongerDegraded() {
    var driver = Self.degradeDriver()
    Self.degradeBoth(&driver)
    let commands = driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    #expect(driver.machine.degraded.keys.sorted() == [Fix.relayB])
    #expect(commands.contains(.cancelTimer(.degraded(Fix.relayA))))
    #expect(Self.scheduled(commands, .replan).count == 1)
    driver.send(.timer(.replan))
    #expect(driver.machine.plan.relays.contains(Fix.relayA))
  }

  @Test(arguments: [SyncInput.networkPath(available: true), .foreground, .resume])
  func recoveryLiftsEveryDegradationInOneReplan(_ recovery: SyncInput) {
    var driver = Self.degradeDriver()
    Self.degradeBoth(&driver)
    switch recovery {
    case .networkPath: driver.send(.networkPath(available: false))
    case .foreground: driver.send(.background)
    default: break
    }
    let commands = driver.send(recovery)
    #expect(driver.machine.degraded.isEmpty, "\(recovery)")
    #expect(
      commands.contains(.cancelTimer(.degraded(Fix.relayA))) && commands.contains(.cancelTimer(.degraded(Fix.relayB))))
    #expect(Self.planned(commands).count == 1, "\(recovery): one replan")
    #expect(Set(driver.machine.plan.relays) == [Fix.relayA, Fix.relayB, Self.relayE])
  }

  @Test func noRelayIsDegradedWhileMostReportedRelaysFail() {
    var driver = Self.degradeDriver()
    // E fails too: no relay of the plan is open and all three are failing, so the cause is our network.
    driver.send(.relayStatus(Self.relayE, Self.failing(1)))
    for failures in 1...6 {
      for relay in [Fix.relayA, Fix.relayB] { driver.send(.relayStatus(relay, Self.failing(failures))) }
    }
    #expect(driver.machine.degraded.isEmpty)
    #expect(Set(driver.machine.plan.relays) == [Fix.relayA, Fix.relayB, Self.relayE])
  }

  @Test func relaysThatKeepFailingAreDegradedAndReplannedInOneBatch() {
    var driver = Self.degradeDriver()
    var commands: [SyncCommand] = []
    for failures in 1...3 { commands += driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    #expect(driver.machine.degraded.isEmpty, "three failures are not enough")
    #expect(Self.scheduled(commands, .replan).isEmpty)
    commands = driver.send(.relayStatus(Fix.relayA, Self.failing(4)))
    #expect(driver.machine.degraded == [Fix.relayA: driver.now + .minutes(5)])
    #expect(Self.scheduled(commands, .degraded(Fix.relayA)) == [driver.now + .minutes(5)])
    #expect(Self.scheduled(commands, .replan) == [driver.now + .seconds(1)])
    #expect(Self.planned(commands).isEmpty, "the replan waits for the tick")
    // B fails in the same tick: no second replan is scheduled.
    commands = []
    for failures in 1...4 { commands += driver.send(.relayStatus(Fix.relayB, Self.failing(failures))) }
    #expect(Set(driver.machine.degraded.keys) == [Fix.relayA, Fix.relayB])
    #expect(Self.scheduled(commands, .replan).isEmpty)
    let tick = driver.now + .seconds(1)
    driver.now = tick
    commands = driver.send(.timer(.replan))
    #expect(Self.planned(commands).count == 1, "one replan for both relays")
    #expect(Set(driver.machine.plan.relays) == [Fix.relayC, Self.relayD, Self.relayE])
    #expect(driver.machine.plan.relaysByAuthor[Fix.authors[0].publicKey] == [Fix.relayC])
    #expect(driver.machine.plan.relaysByAuthor[Fix.authors[1].publicKey] == [Self.relayD])
    #expect(driver.machine.relays[Fix.relayA] == nil && driver.machine.relays[Fix.relayB] == nil)
    #expect(driver.submitted(.fetch).contains { $0.0 == Fix.relayC }, "the authors resume on their new relay")
    // A failure while degraded changes nothing.
    commands = driver.send(.relayStatus(Fix.relayA, Self.failing(5)))
    #expect(commands.isEmpty || Self.scheduled(commands, .replan).isEmpty)
    // The cooldowns end: both are candidates again, in one replan.
    let cooled = driver.now + .minutes(5)
    driver.now = cooled
    commands = driver.send(.timer(.degraded(Fix.relayA)))
    commands += driver.send(.timer(.degraded(Fix.relayB)))
    #expect(driver.machine.degraded.isEmpty)
    #expect(Self.scheduled(commands, .replan).count == 1)
    commands = driver.send(.timer(.replan))
    #expect(Self.planned(commands).count == 1)
    #expect(Set(driver.machine.plan.relays) == [Fix.relayA, Fix.relayB, Self.relayE], "candidates again")
  }

  @Test func aRelayThatFailsAgainAfterItsCooldownIsDegradedAtOnce() {
    var driver = Self.degradeDriver()
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    driver.send(.timer(.replan))
    driver.send(.timer(.degraded(Fix.relayA)))
    driver.send(.timer(.replan))
    #expect(driver.machine.plan.relays.contains(Fix.relayA))
    // Still no healthy connection: the next failure counts as the fifth in a row.
    let commands = driver.send(.relayStatus(Fix.relayA, Self.failing(5)))
    #expect(driver.machine.degraded[Fix.relayA] != nil)
    #expect(Self.scheduled(commands, .replan).count == 1)
  }

  /// The shell closed the degraded relay's session when it left the plan, so after the cooldown it reports from a new
  /// session whose count starts at zero: its first failure still degrades it again.
  @Test func aNewSessionThatFailsAfterTheCooldownIsDegradedAtOnce() {
    var driver = Self.degradeDriver()
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    driver.send(.timer(.replan))
    driver.send(.timer(.degraded(Fix.relayA)))
    driver.send(.timer(.replan))
    #expect(driver.machine.plan.relays.contains(Fix.relayA))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.connecting)))
    driver.send(.relayStatus(Fix.relayA, Self.failing(1)))
    #expect(driver.machine.degraded[Fix.relayA] != nil)
  }

  /// A lift (here a resume) clears the after-cooldown mark too: the relay needs the full count again.
  @Test func aLiftAfterTheCooldownClearsTheAtOnceRule() {
    var driver = Self.degradeDriver()
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    driver.send(.timer(.replan))
    driver.send(.timer(.degraded(Fix.relayA)))
    driver.send(.timer(.replan))
    driver.send(.resume)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.connecting)))
    driver.send(.relayStatus(Fix.relayA, Self.failing(1)))
    #expect(driver.machine.degraded.isEmpty)
  }

  @Test func aRelayThatOpenedAfterItsCooldownNeedsTheFullCountAgain() {
    var driver = Self.degradeDriver()
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    driver.send(.timer(.replan))
    driver.send(.timer(.degraded(Fix.relayA)))
    driver.send(.timer(.replan))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    for failures in 1...3 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    #expect(driver.machine.degraded.isEmpty)
  }

  @Test func aHealthyConnectionResetsTheCount() {
    var driver = Self.degradeDriver()
    for failures in 1...3 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    for failures in 1...3 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    #expect(driver.machine.degraded.isEmpty)
  }

  @Test func aReplanThatAlreadyTookTheChangeIsNotRepeated() {
    var driver = Self.degradeDriver()
    for failures in 1...4 { driver.send(.relayStatus(Fix.relayA, Self.failing(failures))) }
    // An immediate replan (a relay that cannot serve) takes the degraded relay out first.
    driver.send(.routeCannotServe(RelayURL("wss://sync-f.example"), reason: "paid"))
    #expect(Set(driver.machine.plan.relays) == [Fix.relayB, Fix.relayC, Self.relayE])
    let commands = driver.send(.timer(.replan))
    #expect(Self.planned(commands).isEmpty)
  }
}

/// Mobile data mode switched while the sync runs (R7): the plan follows the mobile data budget, and the normal one again.
struct SyncMachineMobileDataTests {
  typealias Fix = SyncFixtures

  @Test func thePlanFollowsMobileDataMode() {
    var config = Fix.config
    config.budget.isLimited = true
    config.budget.relays = 3
    config.budget.mobileData = 1
    config.budget.redundancy = 1
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB], 2: [Fix.relayC]])))
    #expect(driver.machine.plan.relays.count == 3)
    var commands = driver.send(.mobileData(true))
    #expect(driver.machine.mobileData)
    #expect(SyncMachinePlannerInputTests.planned(commands).count == 1)
    #expect(driver.machine.plan.relays.count == 1)
    #expect(driver.machine.plan.unrouted.count == 2)
    commands = driver.send(.mobileData(true))
    #expect(commands.isEmpty, "no change, no replan")
    driver.send(.mobileData(false))
    #expect(driver.machine.plan.relays.count == 3)
  }
}
