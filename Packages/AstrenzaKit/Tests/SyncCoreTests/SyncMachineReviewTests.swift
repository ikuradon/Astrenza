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
    driver.send(.fillGap(GapFillRequest((Fix.now - 7200)...(Fix.now + 3600))))
    #expect(!driver.recorded.isEmpty)
    #expect(driver.recorded.allSatisfy { $0.until <= Fix.now }, "\(driver.recorded)")
    let fetches = driver.submitted(.fetch).count
    driver.send(.fillGap(GapFillRequest((Fix.now + 10)...(Fix.now + 3600))))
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
    driver.unix += 60
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(driver.machine.relays[Fix.relayA]?.live != nil, "the stream goes out again after retention")
    #expect(driver.submitted(.fetch).filter { $0.0 == Fix.relayA }.count == fetchesOnA + 1, "and the relay resumes")
  }

  // MARK: - F4

  static let older = (Fix.now - 7200)...(Fix.now - 3601)

  /// Both relays resumed, retention running, a gap fill held for it.
  static func heldFill() -> SyncDriver {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 2)
    driver.relayEvents[Fix.relayB] = Fix.notes(1, count: 2)
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]])))
    driver.send(.requestRetention)
    #expect(driver.commands.last == .runRetention)
    driver.send(.fillGap(GapFillRequest(older)))
    return driver
  }

  @Test func goingToTheBackgroundDropsRangesHeldForRetention() {
    var driver = Self.heldFill()
    let fetches = driver.submitted(.fetch).count
    driver.send(.background)
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(driver.submitted(.fetch).count == fetches, "nothing is paged in the background")
    for relay in [Fix.relayA, Fix.relayB] {
      #expect(driver.reports.contains(.rangeStopped(relay, Self.older, .paused(.background))), "\(relay)")
    }
  }

  @Test func aRelayDroppedFromThePlanLosesItsHeldRanges() {
    var driver = Self.heldFill()
    // Author 1 moved to relay C: the plan no longer has relay B.
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayC]])))
    #expect(driver.reports.contains(.rangeStopped(Fix.relayB, Self.older, .replanned)))
    let fetches = driver.submitted(.fetch).count
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    let started = driver.submitted(.fetch).dropFirst(fetches)
    #expect(Set(started.map(\.0)) == [Fix.relayA, Fix.relayC], "only relays in the plan page")
  }

  @Test func repeatedGapFillsDuringRetentionAreHeldOnce() {
    var driver = Self.heldFill()
    driver.send(.fillGap(GapFillRequest(Self.older)))
    driver.send(.fillGap(GapFillRequest(Self.older)))
    let fetches = driver.submitted(.fetch).count
    driver.autoAnswer = false
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(driver.submitted(.fetch).count == fetches + 2, "one range per relay")
  }

  // MARK: - F8

  @Test func pagingStartsAgainWhenAnAuthQuestionClosesOnAnOpenRelay() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, authQuestionOpen: true)))
    #expect(driver.machine.ranges.isEmpty, "stalled for AUTH")
    let fetches = driver.submitted(.fetch).count
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    #expect(driver.submitted(.fetch).count == fetches + 1, "the relay resumes once the question is answered")
    #expect(driver.machine.ranges.count == 1)
  }

  // MARK: - F7

  @Test func aLiveEventTheStoreDidNotWriteCutsTheRelaysOpenRanges() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 2)
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    // The page was served before this note reached the relay; the live stream brings it and the write fails.
    let late = Fix.authors[0].sign(createdAt: Fix.now - 100, kind: 1, content: "late note")
    driver.send(.events(Fix.relayA, live, [late], unstored: [late.id]))
    while let id = driver.pending.keys.first { driver.answer(id) }
    #expect(driver.reports.contains(.liveUnstored(Fix.relayA, [late.id])))
    #expect(driver.recorded.allSatisfy { $0.since > late.createdAt }, "\(driver.recorded)")
    #expect(!driver.recorded.isEmpty)
    // A failed live event newer than every open range cuts nothing.
    var other = SyncDriver()
    other.autoAnswer = false
    other.send(.start(Fix.setup([0: [Fix.relayA]])))
    let stream = try #require(other.machine.relays[Fix.relayA]?.live)
    let newer = Fix.authors[0].sign(createdAt: Fix.now + 5, kind: 1, content: "newer note")
    other.send(.events(Fix.relayA, stream, [newer], unstored: [newer.id]))
    while let id = other.pending.keys.first { other.answer(id) }
    #expect(other.recorded.map { $0.since...$0.until } == [(Fix.now - 3600)...Fix.now])
  }
}
