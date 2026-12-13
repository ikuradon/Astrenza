import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// A live piece is recorded only above coverage its relay's pages reached (decision 0002, "Live coverage"): after an
/// absence, a stream served while the relay's resume is queued, still paging or cut short sits above a hole no page
/// covered. Recording it would make the next resume, and every one after it, start above the hole, which would then
/// never be paged.
struct SyncMachineLiveHoleTests {
  typealias Fix = SyncFixtures
  typealias Live = SyncMachineLiveCoverageTests
  typealias Absence = SyncMachineLongAbsenceTests

  /// Where the stored coverage of author 0 ends: twelve hours before the launch.
  static let old = Fix.now - 12 * 3600

  static func stored(_ relays: [RelayURL]) -> CoverageSnapshot {
    Absence.coverage(relays.map { .init(0, $0, (old - 3600)...old) })
  }

  /// Author 0 on relay A after the absence: the resume's page went out and is not answered yet, the stream went out
  /// with it and is served. Returns the page.
  static func opened() throws -> (SyncDriver, RequestID) {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 400, newest: Fix.now - 10, step: 120)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: stored([Fix.relayA]))))
    let page = try #require(driver.pending.keys.first)
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    driver.send(.streamServed(Fix.relayA, live))
    return (driver, page)
  }

  /// Five minutes of live reading, then the app leaves: what is recorded then.
  static func leaves(_ driver: inout SyncDriver) -> [CoverageInterval] {
    driver.unix = Fix.now + 300
    driver.send(.heard(Fix.relayA))
    let mark = driver.commands.count
    driver.send(.background)
    return Live.recorded(driver, after: mark)
  }

  /// A launch an hour later from what the store holds: its resume of `relay` starts just above the coverage before the
  /// absence, and the absence is a gap row from there.
  static func expectTheAbsenceKept(_ driver: SyncDriver, on relay: RelayURL = Fix.relayA) {
    var next = SyncDriver()
    next.autoAnswer = false
    next.unix = Fix.now + 3600
    for relay in driver.machine.plan.relays { next.send(.relayStatus(relay, SyncDriver.status(.open))) }
    let routes = driver.machine.plan.relays
    next.send(.start(Fix.setup([0: routes], coverage: driver.machine.coverage)))
    let starts = next.machine.ranges.values.filter { $0.relay == relay }.map(\.since)
    #expect(starts.min() == old + 1, "the next resume of \(relay) starts at \(starts)")
    let rows = next.machine.homeGaps(unixNow: next.unix).rows
    #expect(rows.first?.lowerBound == old + 1 && rows.first.map { $0.upperBound >= Fix.now } == true, "rows \(rows)")
  }

  @Test func aResumeOutOfTimeRecordsNoPieceAboveIt() throws {
    var (driver, _) = try Self.opened()
    let range = try #require(driver.machine.ranges.values.first)
    driver.unix = Fix.now + 30
    driver.send(.timer(.range(range.id)))
    #expect(driver.machine.ranges.isEmpty)
    #expect(Self.leaves(&driver).isEmpty)
    Self.expectTheAbsenceKept(driver)
  }

  @Test func aResumeClosedWithAnErrorRecordsNoPieceAboveIt() throws {
    var (driver, page) = try Self.opened()
    driver.answer(page, ends: [.closed(RelayReason("error: shutting down"))])
    #expect(driver.machine.ranges.isEmpty)
    #expect(Self.leaves(&driver).isEmpty)
    Self.expectTheAbsenceKept(driver)
  }

  @Test func leavingWhileTheResumePagesRecordsNoPiece() throws {
    var (driver, _) = try Self.opened()
    #expect(Self.leaves(&driver).isEmpty)
    Self.expectTheAbsenceKept(driver)
  }

  /// Resume budget one: one relay resumes, the other waits in the queue; its connection drops and comes back, so its
  /// stream goes out and is served before its resume ran. Leaving records nothing there; and when the budget frees
  /// first instead, its resume pages from the coverage before the absence, not from above the stream.
  @Test(arguments: [false, true])
  func aStreamServedBeforeItsResumeRanRecordsNoPiece(budgetFreesFirst: Bool) throws {
    var config = Fix.config
    config.budget.resume = 1
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    for relay in [Fix.relayA, Fix.relayB] {
      driver.relayEvents[relay] = Fix.notes(0, count: 400, newest: Fix.now - 10, step: 120)
      driver.send(.relayStatus(relay, SyncDriver.status(.open)))
    }
    driver.send(.start(Fix.setup([0: [Fix.relayA, Fix.relayB]], coverage: Self.stored([Fix.relayA, Fix.relayB]))))
    let queued = try #require(driver.machine.resumeQueue.first)
    driver.unix = Fix.now + 5
    driver.send(.relayStatus(queued, SyncDriver.status(.waiting)))
    driver.send(.relayStatus(queued, SyncDriver.status(.open)))
    let live = try #require(driver.machine.relays[queued]?.live)
    driver.send(.streamServed(queued, live))
    #expect(driver.machine.resumeQueue == [queued])
    driver.unix = Fix.now + 300
    driver.send(.heard(queued))
    let mark = driver.commands.count
    if budgetFreesFirst {
      while let id = driver.pending.keys.sorted(by: { $0.description < $1.description }).first(where: {
        driver.pending[$0]?.relay != queued
      }) { driver.answer(id) }
      #expect(driver.machine.resumeQueue.isEmpty)
      let starts = driver.machine.ranges.values.filter { $0.relay == queued }.map(\.since)
      #expect(starts.min() == Self.old + 1, "the resume of the queued relay starts at \(starts)")
    } else {
      driver.send(.background)
    }
    #expect(!Live.recorded(driver, after: mark).contains { $0.relay == queued && $0.since > Self.old })
    if !budgetFreesFirst { Self.expectTheAbsenceKept(driver, on: queued) }
  }
}
