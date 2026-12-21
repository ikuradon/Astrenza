import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// An event a relay showed that the store did not write keeps its second out of every claim on that relay, whichever
/// load makes the claim and in whichever order the report and the claim arrive (decision 0002, "Sync, coverage and
/// gaps"): a tap over the same seconds, a range that starts again under new limits or on a new session, a slice stopped
/// by the path's cost. A write that succeeds claims as before.
struct SyncMachineFailedWriteTests {
  typealias Fix = SyncFixtures

  /// The upper end of a gap below the stored window, and the post in it whose write fails.
  static let upper = Fix.now - 14_400
  static let seconds = (upper - 3600)...upper
  static let lost = Fix.authors[0].sign(createdAt: upper - 5, kind: 1, content: "lost")

  /// Author 0 on relay A, covered over the last hour; nothing is answered until the test answers it.
  static func world(_ mutant: EndSliceMutant? = nil) -> SyncDriver {
    var config = Fix.config
    config.backfillPosts = 0
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.machine.endMutant = mutant
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.meteredPath(false))
    driver.send(
      .start(
        Fix.setup(
          [0: [Fix.relayA]],
          coverage: SyncMachineLongAbsenceTests.coverage([.init(0, Fix.relayA, (Fix.now - 3600)...Fix.now)]))))
    return driver
  }

  static func covered(_ driver: SyncDriver, _ second: Int64 = lost.createdAt) -> Bool {
    driver.machine.coverage.covered(Fix.authors[0].publicKey, on: Fix.relayA).contains { $0.contains(second) }
  }

  static func first(_ driver: SyncDriver, besides: Set<RequestID> = []) -> RequestID? {
    driver.pending.keys.filter { !besides.contains($0) }.min(by: { $0.description < $1.description })
  }

  static func drain(_ driver: inout SyncDriver) {
    while let id = first(driver) { driver.answer(id) }
  }

  static func report(_ driver: inout SyncDriver, _ request: RequestID, fails: Bool) {
    driver.send(.events(Fix.relayA, request, [lost], unstored: fails ? [lost.id] : []))
  }

  /// The lost post's second ends covered exactly when its write succeeded.
  static func verdict(_ driver: SyncDriver, fails: Bool) -> [String] {
    covered(driver) == !fails ? [] : ["the post's second covered: \(covered(driver))"]
  }

  // MARK: - Another load over the same seconds

  enum Overlap: CaseIterable { case reportBeforeTheTapsClaim, reportAfterTheTapsClaim }

  /// A gap fill's request is out when a tap of the same seconds goes out beside it and is answered without the post;
  /// the post arrives on the first request before or after the tap's claim.
  static func overlap(_ order: Overlap, fails: Bool) -> [String] {
    var driver = world()
    driver.send(.fillGap(GapFillRequest(seconds)))
    guard let request = first(driver) else { return ["the fill sent nothing"] }
    driver.send(.fillGap(GapFillRequest(seconds)))
    guard first(driver, besides: [request]) != nil else { return ["the tap sent nothing beside the fill"] }
    if order == .reportBeforeTheTapsClaim { report(&driver, request, fails: fails) }
    while let tap = first(driver, besides: [request]) { driver.answer(tap) }
    guard covered(driver) || order == .reportBeforeTheTapsClaim && fails else {
      return ["the tap claimed nothing over the post"]
    }
    if order == .reportAfterTheTapsClaim { report(&driver, request, fails: fails) }
    driver.pending[request] = nil
    driver.send(.finished(Fix.relayA, request, RequestOutcome(ends: [.eose(hints: nil)])))
    drain(&driver)
    return verdict(driver, fails: fails)
  }

  @Test(arguments: Overlap.allCases, [true, false])
  func aTapAnsweredWithoutThePostNeverCoversItsFailedWrite(_ order: Overlap, fails: Bool) {
    let problems = Self.overlap(order, fails: fails)
    #expect(problems.isEmpty, "\(problems)")
  }

  // MARK: - A range that starts again

  enum Replacement: CaseIterable {
    case reportBeforeTheReplacement, reportBeforeTheNewClaim, reportAfterTheNewClaim
  }

  /// A gap fill's request brings the post, and the relay's session is replaced: the range starts again on the new one,
  /// whose answer lacks the post. The report reaches the machine before the replacement, between it and the new
  /// claim, or after that claim.
  static func replaced(_ order: Replacement, fails: Bool, _ mutant: EndSliceMutant? = nil) -> [String] {
    var driver = world(mutant)
    driver.send(.fillGap(GapFillRequest(seconds)))
    guard let request = first(driver) else { return ["the fill sent nothing"] }
    if order == .reportBeforeTheReplacement { report(&driver, request, fails: fails) }
    driver.send(.sessionReplaced(Fix.relayA))
    driver.pending[request] = nil
    guard first(driver) != nil else { return ["the range did not start again"] }
    if order == .reportBeforeTheNewClaim { report(&driver, request, fails: fails) }
    drain(&driver)
    if order == .reportAfterTheNewClaim {
      guard covered(driver) else { return ["the new session's answer claimed nothing over the post"] }
      report(&driver, request, fails: fails)
    }
    return verdict(driver, fails: fails)
  }

  @Test(arguments: Replacement.allCases, [true, false])
  func aReplacedSessionNeverCoversAFailedWrite(_ order: Replacement, fails: Bool) {
    let problems = Self.replaced(order, fails: fails)
    #expect(problems.isEmpty, "\(problems)")
  }

  enum LimitChange: CaseIterable { case reportBeforeTheNewLimit, reportAfterTheNewLimit }

  /// A gap fill's request brings the post, the relay's `max_limit` changes under the range and the request ends: the
  /// range starts again under the new limit and its answers lack the post.
  static func limitChanged(_ order: LimitChange, fails: Bool, _ mutant: EndSliceMutant? = nil) -> [String] {
    var driver = world(mutant)
    driver.send(.fillGap(GapFillRequest(seconds)))
    guard let request = first(driver) else { return ["the fill sent nothing"] }
    if order == .reportBeforeTheNewLimit { report(&driver, request, fails: fails) }
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: RelayInformation(maxLimit: 3))))
    if order == .reportAfterTheNewLimit { report(&driver, request, fails: fails) }
    driver.pending[request] = nil
    driver.send(.finished(Fix.relayA, request, RequestOutcome(ends: [.eose(hints: nil)])))
    guard first(driver) != nil else { return ["the range did not start again"] }
    drain(&driver)
    return verdict(driver, fails: fails)
  }

  @Test(arguments: LimitChange.allCases, [true, false])
  func aRangeRestartedByANewLimitNeverCoversAFailedWrite(_ order: LimitChange, fails: Bool) {
    let problems = Self.limitChanged(order, fails: fails)
    #expect(problems.isEmpty, "\(problems)")
  }

  // MARK: - A slice stopped by the path's cost

  enum Stop: CaseIterable { case reportBeforeTheStop, reportBeforeTheTapsClaim, reportAfterTheTapsClaim }

  /// A slice's request is out when the path turns metered: the slice stops, keeping only what its answered pages
  /// proved, and a tap of the slice's seconds is answered without the post. The post's report reaches the machine
  /// before the stop, before the tap's claim or after it.
  static func costStop(_ order: Stop, fails: Bool) -> [String] {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.relayEvents[Fix.relayA] = EndWorld.notes(0, count: 10, step: 600)
    world.driver.autoAnswer = false
    guard let request = world.loader.nextSlice(lowest: world.lowest) else { return ["no slice"] }
    let slice = request.slice(unixNow: world.driver.unix)
    let lost = Fix.authors[0].sign(createdAt: slice.lowerBound + 600, kind: 1, content: "lost in the slice")
    world.driver.send(.loadOlder(request))
    guard let sliceRequest = first(world.driver) else { return ["the slice sent nothing"] }
    let report = { (world: inout EndWorld) in
      _ = world.driver.send(.events(Fix.relayA, sliceRequest, [lost], unstored: fails ? [lost.id] : []))
    }
    if order == .reportBeforeTheStop { report(&world) }
    world.driver.send(.meteredPath(true))
    guard world.driver.cancelled.contains(sliceRequest) else { return ["the cost did not stop the slice"] }
    world.driver.send(.finished(Fix.relayA, sliceRequest, RequestOutcome(ends: [.cancelled])))
    if order == .reportBeforeTheTapsClaim { report(&world) }
    world.driver.send(.fillGap(GapFillRequest(slice)))
    guard first(world.driver) != nil else { return ["the tap sent nothing"] }
    drain(&world.driver)
    if order == .reportAfterTheTapsClaim {
      guard covered(world.driver, lost.createdAt) else { return ["the tap claimed nothing over the post"] }
      report(&world)
    }
    return covered(world.driver, lost.createdAt) == !fails ? [] : ["the post's second covered"]
  }

  @Test(arguments: Stop.allCases, [true, false])
  func aSliceStoppedByThePathsCostLeavesItsFailedWriteUncovered(_ order: Stop, fails: Bool) {
    let problems = Self.costStop(order, fails: fails)
    #expect(problems.isEmpty, "\(problems)")
  }

  // MARK: - The ledger

  /// The post's second alone is withdrawn: a second failed write a minute lower leaves the seconds between the two
  /// covered.
  @Test func aFailedWriteWithdrawsOnlyItsSecond() {
    var driver = Self.world()
    driver.send(.fillGap(GapFillRequest(Self.seconds)))
    guard let request = Self.first(driver) else {
      Issue.record("the fill sent nothing")
      return
    }
    Self.drain(&driver)
    #expect(Self.covered(driver, Self.upper - 30))
    let lower = Fix.authors[0].sign(createdAt: Self.upper - 65, kind: 1, content: "lower")
    driver.send(.events(Fix.relayA, request, [Self.lost, lower], unstored: [Self.lost.id, lower.id]))
    #expect(!Self.covered(driver))
    #expect(!Self.covered(driver, lower.createdAt))
    #expect(Self.covered(driver, Self.upper - 30))
  }

  /// Once a later answer stores the post, its second may be claimed again.
  @Test func aWriteThatSucceedsLaterClearsTheFailure() {
    var driver = Self.world()
    driver.send(.fillGap(GapFillRequest(Self.seconds)))
    guard let request = Self.first(driver) else {
      Issue.record("the fill sent nothing")
      return
    }
    Self.report(&driver, request, fails: true)
    Self.drain(&driver)
    #expect(!Self.covered(driver))
    #expect(driver.machine.recorder.failedWrites[Fix.relayA]?[Self.lost.id] != nil)
    driver.relayEvents[Fix.relayA] = [Self.lost]
    driver.send(.fillGap(GapFillRequest(Self.seconds)))
    Self.drain(&driver)
    #expect(Self.covered(driver))
    #expect(driver.machine.recorder.failedWrites.isEmpty)
  }
}
