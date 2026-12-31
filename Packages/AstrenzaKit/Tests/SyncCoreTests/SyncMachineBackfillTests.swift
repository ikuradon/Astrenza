import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The automatic backfill after an absence (decision 0002, "Backfill after an absence"): after the resume of a return,
/// the gap rows of the day before it load newest first, on a path that is not metered and outside mobile data mode, up
/// to a bound, never a row on screen, giving way to what the user asks for.
struct SyncMachineBackfillTests {
  typealias Fix = SyncFixtures

  static let hour: Int64 = 3600

  static func coverage(_ ranges: [ClosedRange<Int64>]) -> CoverageSnapshot {
    var snapshot = CoverageSnapshot(kinds: SyncConfig().kinds)
    let shape = Filter(authors: [Fix.authors[0].publicKey], kinds: SyncConfig().kinds).shape
    for range in ranges {
      snapshot.record(
        CoverageInterval(relay: Fix.relayA, shape: shape, since: range.lowerBound, until: range.upperBound))
    }
    return snapshot
  }

  /// Author 0 on relay A, a note every three minutes for `hours` hours up to now, the stored coverage `covered`: the
  /// sync started on an open relay, its resume pages unanswered.
  static func returned(
    covered: [ClosedRange<Int64>], hours: Int64 = 8, config: SyncConfig = Fix.config, metered: Bool = false
  ) -> SyncDriver {
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: Int(hours * 20), newest: Fix.now - 10, step: 180)
    if !metered { driver.send(.meteredPath(false)) }
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: coverage(covered))))
    return driver
  }

  /// Back after eight hours: the coverage ends eight hours ago.
  static func afterEightHours(config: SyncConfig = Fix.config, metered: Bool = false) -> SyncDriver {
    returned(covered: [(Fix.now - 10 * Self.hour)...(Fix.now - 8 * Self.hour)], config: config, metered: metered)
  }

  /// Answers the oldest pending fetch; false when none is pending.
  @discardableResult
  static func answerNext(_ driver: inout SyncDriver, ends: [ChunkEnd]? = nil) -> Bool {
    guard let id = driver.pending.keys.min(by: { $0.description < $1.description }) else { return false }
    driver.answer(id, ends: ends)
    return true
  }

  /// Answers fetches while `condition` holds, up to a generous cap.
  static func answer(_ driver: inout SyncDriver, while condition: (SyncMachine) -> Bool = { _ in true }) {
    var answered = 0
    while condition(driver.machine), answered < 10_000, answerNext(&driver) { answered += 1 }
    #expect(answered < 10_000, "the fetches never end")
  }

  /// The resume's two pages (they share a second).
  static let resumed = 9

  static func notes(_ driver: SyncDriver) -> [Event] { driver.relayEvents[Fix.relayA] ?? [] }

  static func storedNotes(_ driver: SyncDriver, in range: ClosedRange<Int64>) -> Int {
    notes(driver).count { range.contains($0.createdAt) && driver.stored.contains($0.id) }
  }

  static func rows(_ driver: SyncDriver) -> [ClosedRange<Int64>] {
    driver.machine.homeGaps(unixNow: driver.unix).rows
  }

  static func backfillStops(_ driver: SyncDriver) -> Int {
    driver.reports.count { if case .rangeStopped(_, _, .backfillStopped) = $0 { true } else { false } }
  }

  @Test func aReturnLoadsItsAbsenceAfterItsResumeEnds() {
    var driver = Self.afterEightHours()
    #expect(driver.machine.isResuming)
    #expect(driver.machine.backfill?.returned == Fix.now)
    #expect(!driver.machine.isBackfilling)
    var overlapped = false
    Self.answer(&driver) { machine in
      overlapped = overlapped || (machine.isBackfilling && machine.isResuming)
      return machine.isResuming
    }
    #expect(!overlapped, "nothing is backfilled while the resume runs")
    #expect(driver.stored.count == Self.resumed)
    #expect(Self.rows(driver).count == 1)
    #expect(driver.machine.isBackfilling, "it loads the gap once the resume ended")
    #expect(driver.machine.ranges.values.allSatisfy { $0.purpose == .gap })
    #expect(!driver.machine.isFillingGap, "a gap the user loads is not running")
    let resumedOldest = Self.notes(driver).filter { driver.stored.contains($0.id) }.map(\.createdAt).min() ?? 0
    #expect(
      driver.machine.ranges.values.allSatisfy { $0.until <= resumedOldest },
      "it starts below what the resume fetched, before the store confirmed it")

    Self.answer(&driver)
    #expect(driver.stored.count == Self.notes(driver).count, "every note of the absence")
    #expect(Self.rows(driver).isEmpty)
    #expect(driver.machine.backfill == nil, "the return is loaded")
  }

  @Test(arguments: ["metered path", "mobile data mode"])
  func aMeteredPathOrMobileDataModeLoadsNothing(_ cost: String) {
    var config = Fix.config
    config.mobileData = cost == "mobile data mode"
    var driver = Self.afterEightHours(config: config, metered: cost == "metered path")
    Self.answer(&driver)
    #expect(driver.stored.count == Self.resumed, "only the resume's pages")
    #expect(driver.machine.fills == 0, "no gap was asked for")
    #expect(Self.rows(driver).count == 1)
    #expect(driver.machine.backfill != nil, "it waits for a path it may use")
  }

  /// The relay diagnostics' line: the absence forgets its count once the return is done, and a later return with
  /// nothing to fill leaves it.
  @Test func itSaysWhatItBroughtAndWhenNothingWasMissing() {
    var driver = Self.afterEightHours()
    #expect(driver.machine.ownFill == nil)
    Self.answer(&driver)
    let filled = Self.notes(driver).filter { driver.stored.contains($0.id) }.dropFirst(Self.resumed)
    // The post at the edge of the resume's pages comes twice.
    #expect(driver.machine.backfill == nil && driver.machine.ownFill?.posts == filled.count + 1)
    #expect(driver.machine.ownFill?.times?.lowerBound == filled.map(\.createdAt).min())
    let kept = driver.machine.ownFill
    driver.send(.background)
    driver.send(.foreground)
    Self.answer(&driver)
    #expect(driver.machine.backfill == nil && driver.machine.ownFill == kept)

    var whole = Self.returned(covered: [(Fix.now - 48 * Self.hour)...(Fix.now - 300)])
    Self.answer(&whole)
    #expect(whole.machine.ownFill == OwnFill(returned: Fix.now))
  }

  @Test func itStopsAtItsBound() {
    var config = Fix.config
    config.backfillPosts = 12
    var driver = Self.afterEightHours(config: config)
    Self.answer(&driver) { $0.isResuming }
    let resumed = driver.stored.count
    Self.answer(&driver)
    let loaded = driver.stored.count - resumed
    #expect(loaded >= 12)
    #expect(loaded <= 12 + config.pageLimit, "at most the page that crossed the bound")
    #expect(Self.backfillStops(driver) >= 1)
    #expect(driver.machine.backfill == nil)
    #expect(driver.pending.isEmpty)
    let gap = Self.rows(driver)
    #expect(gap.count == 1, "the rest of the absence stays a gap")
    let newest = Self.notes(driver).filter { !driver.stored.contains($0.id) }.map(\.createdAt).max() ?? 0
    #expect(gap.first.map { $0.contains(newest) } ?? false, "loaded newest first, what is left is below")
  }

  @Test func itReachesADayBeforeTheReturn() {
    var config = Fix.config
    config.gapPages = 200
    var driver = Self.returned(
      covered: [(Fix.now - 34 * Self.hour)...(Fix.now - 30 * Self.hour)], hours: 30, config: config)
    Self.answer(&driver)
    let floor = Fix.now - config.backfillReach
    let older = Self.notes(driver).filter { $0.createdAt < floor }
    let newer = Self.notes(driver).filter { $0.createdAt >= floor }
    #expect(newer.allSatisfy { driver.stored.contains($0.id) }, "the day before the return loads")
    #expect(older.allSatisfy { !driver.stored.contains($0.id) }, "nothing older than a day loads")
    #expect(Self.rows(driver).contains { $0.upperBound == floor - 1 }, "the older part stays a gap row")
  }

  /// Two gap rows: the newer one on screen is left to the user until it leaves the screen.
  @Test func aGapRowOnScreenIsNotLoaded() {
    var driver = Self.returned(covered: [
      (Fix.now - 10 * Self.hour)...(Fix.now - 8 * Self.hour), (Fix.now - 5 * Self.hour)...(Fix.now - 4 * Self.hour),
    ])
    let onScreen = (Fix.now - 4 * Self.hour + 1)...Fix.now
    driver.send(.gapsOnScreen([onScreen]))
    Self.answer(&driver)
    let older = (Fix.now - 8 * Self.hour + 1)...(Fix.now - 5 * Self.hour - 1)
    let newer = (Fix.now - 4 * Self.hour + 1)...Fix.now
    #expect(Self.storedNotes(driver, in: older) == Self.notes(driver).count { older.contains($0.createdAt) })
    #expect(Self.storedNotes(driver, in: newer) == Self.resumed, "only the resume's pages above the row on screen")
    #expect(driver.machine.backfill != nil, "the row on screen waits")

    driver.send(.gapsOnScreen([]))
    Self.answer(&driver)
    #expect(Self.storedNotes(driver, in: newer) == Self.notes(driver).count { newer.contains($0.createdAt) })
    #expect(Self.rows(driver).isEmpty, "it loads once off screen")
    #expect(driver.machine.backfill == nil)
  }

  @Test func aGapTheUserLoadsStopsItUntilThatLoadEnds() throws {
    var driver = Self.afterEightHours()
    Self.answer(&driver) { $0.isResuming }
    Self.answerNext(&driver)
    #expect(driver.machine.isBackfilling)
    let row = try #require(Self.rows(driver).first)
    let backfillPages = Set(driver.pending.keys)

    driver.send(.fillGap(GapFillRequest(row)))
    #expect(!driver.machine.isBackfilling)
    #expect(Self.backfillStops(driver) == 1)
    #expect(backfillPages.isSubset(of: Set(driver.cancelled)), "its pages are cancelled")
    #expect(driver.machine.isFillingGap)
    var overlapped = false
    Self.answer(&driver) { machine in
      overlapped = overlapped || (machine.isFillingGap && machine.isBackfilling)
      return true
    }
    #expect(!overlapped, "the backfill waits while the user's load runs")
    #expect(driver.stored.count == Self.notes(driver).count)
  }

  @Test func aPullStopsItUntilThePullsResumeEnds() {
    var driver = Self.afterEightHours()
    Self.answer(&driver) { $0.isResuming }
    Self.answerNext(&driver)
    #expect(driver.machine.isBackfilling)

    driver.unix += 60
    driver.send(.resume)
    #expect(!driver.machine.isBackfilling)
    #expect(driver.machine.isResuming)
    #expect(Self.backfillStops(driver) == 1)
    var overlapped = false
    Self.answer(&driver) { machine in
      overlapped = overlapped || (machine.isResuming && machine.isBackfilling)
      return true
    }
    #expect(!overlapped, "the backfill waits for the pull's resume")
    #expect(driver.stored.count == Self.notes(driver).count, "and then loads the rest")
  }

  @Test(arguments: [true, false])
  func aMeteredPathOrMobileDataModeStopsItUntilItEnds(metered: Bool) {
    var driver = Self.afterEightHours()
    Self.answer(&driver) { $0.isResuming }
    Self.answerNext(&driver)
    #expect(driver.machine.isBackfilling)
    let before = driver.stored.count

    driver.send(metered ? .meteredPath(true) : .mobileData(true))
    #expect(!driver.machine.isBackfilling)
    #expect(Self.backfillStops(driver) == 1)
    Self.answer(&driver)
    #expect(driver.stored.count == before, "nothing more loads")
    #expect(Self.rows(driver).count == 1)

    driver.send(metered ? .meteredPath(false) : .mobileData(false))
    Self.answer(&driver)
    #expect(driver.stored.count == Self.notes(driver).count, "the rest loads on the free path")
  }

  /// A relaunch on mobile data left the older part of an absence as a gap row (its coverage keeps the row); the next
  /// launch, on a free path, loads it although it is older than the relaunch before.
  @Test func aLaterLaunchLoadsTheAbsenceBeforeAnEarlierRelaunch() {
    let resumed = (Fix.now - 3600 - 1800)...(Fix.now - 3600)
    var driver = Self.returned(covered: [(Fix.now - 12 * Self.hour)...(Fix.now - 9 * Self.hour), resumed], hours: 12)
    let absence = (Fix.now - 9 * Self.hour + 1)...(resumed.lowerBound - 1)
    #expect(absence.upperBound < driver.machine.windowStart, "the absence is below this launch's window")
    #expect(Self.rows(driver).contains { $0.overlaps(absence) })
    Self.answer(&driver)
    #expect(Self.storedNotes(driver, in: absence) == Self.notes(driver).count { absence.contains($0.createdAt) })
    #expect(!Self.rows(driver).contains { $0.overlaps(absence) })
  }

  /// A gap a relay refuses is not asked for again on this return.
  @Test func aGapThatCouldNotLoadIsNotAskedForAgain() {
    var driver = Self.afterEightHours()
    Self.answer(&driver) { $0.isResuming }
    #expect(driver.machine.isBackfilling)
    var refused = 0
    while driver.machine.isBackfilling, refused < 20, Self.answerNext(&driver, ends: [.refused("blocked")]) {
      refused += 1
    }
    #expect(refused >= 1)
    #expect(refused < 20, "the refused gap is asked for again and again")
    #expect(driver.machine.backfill == nil)
    #expect(driver.pending.isEmpty)
    #expect(Self.rows(driver).count == 1)
  }
}
