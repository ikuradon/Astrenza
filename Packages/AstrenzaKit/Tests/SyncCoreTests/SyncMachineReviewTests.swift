import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The sequences review r1 of the sync machine found (one test per finding, each failing before its fix).
struct SyncMachineReviewTests {
  typealias Fix = SyncFixtures

  // MARK: - F6

  @Test func aGapFillNeverRecordsTimeAfterNow() {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.fillGap((Fix.now - 7200)...(Fix.now + 3600)))
    #expect(!driver.recorded.isEmpty)
    #expect(driver.recorded.allSatisfy { $0.until <= Fix.now }, "\(driver.recorded)")
    let fetches = driver.submitted(.fetch).count
    driver.send(.fillGap((Fix.now + 10)...(Fix.now + 3600)))
    #expect(driver.submitted(.fetch).count == fetches, "a window wholly in the future is ignored")
  }

  // MARK: - F9

  @Test func aNewStartForgetsRelaysThatCouldNotServe() {
    var driver = SyncDriver()
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.routeCannotServe(Fix.relayA, reason: "auth-required"))
    #expect(driver.machine.plan.unrouted[Fix.authors[0].publicKey] == .cannotServe)
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    #expect(driver.machine.cannotServe.isEmpty)
    #expect(driver.machine.plan.relays == [Fix.relayA])
  }

  @Test func aRouteThatBecomesUsableIsPlannedAgainAndItsAuthorsBecomeGapsAgain() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.routeCannotServe(Fix.relayA, reason: "auth-required"))
    let window = (Fix.now - 3600)...Fix.now
    #expect(driver.machine.gaps(in: window).listed == [Fix.authors[0].publicKey: .cannotServe])
    let fetches = driver.submitted(.fetch).count
    driver.send(.routeUsable(Fix.relayA))
    #expect(driver.machine.cannotServe.isEmpty)
    #expect(driver.machine.plan.relays == [Fix.relayA])
    #expect(driver.machine.gaps(in: window).missing[Fix.authors[0].publicKey] == [window])
    #expect(driver.submitted(.fetch).count == fetches + 1, "the relay resumes")
    // A relay that was never refused changes nothing.
    let commands = driver.send(.routeUsable(Fix.relayB))
    #expect(commands.isEmpty)
  }

  // MARK: - F3

  /// Answers every pending page of the relay.
  static func answerAll(_ driver: inout SyncDriver, on relay: RelayURL) {
    while let id = driver.pending.first(where: { $0.value.relay == relay })?.key { driver.answer(id) }
  }

  @Test func aRelayThatReconnectsWhileRetentionWaitsGetsItsStreamAndResumeAfterIt() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    Self.answerAll(&driver, on: Fix.relayA)
    #expect(driver.machine.relays[Fix.relayA]?.live != nil)
    // Retention waits for relay B's page; meanwhile relay A drops and comes back.
    driver.send(.requestRetention)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.waiting)))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    Self.answerAll(&driver, on: Fix.relayB)
    #expect(driver.commands.last == .runRetention)
    let fetchesOnA = driver.submitted(.fetch).filter { $0.0 == Fix.relayA }.count
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(driver.machine.relays[Fix.relayA]?.live != nil, "the stream goes out again after retention")
    #expect(driver.submitted(.fetch).filter { $0.0 == Fix.relayA }.count == fetchesOnA + 1, "and the relay resumes")
  }
}
