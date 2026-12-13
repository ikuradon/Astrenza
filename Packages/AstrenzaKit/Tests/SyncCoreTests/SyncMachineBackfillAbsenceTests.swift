import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The backfill's bound is per absence (decision 0002, "Backfill after an absence"): within one machine an absence is
/// the time between the previous return and this one, its posts count against its own bound whichever return loads
/// them, and a backfill a pause or a new plan stopped goes on with what is left.
struct SyncMachineBackfillAbsenceTests {
  typealias Fix = SyncFixtures
  typealias Base = SyncMachineBackfillTests

  static let bound = 12
  static let hour = Base.hour

  static var config: SyncConfig {
    var config = Fix.config
    config.backfillPosts = bound
    return config
  }

  /// The seconds of the first absence: from the end of its coverage to the first return.
  static let first = (Fix.now - 8 * hour + 1)...(Fix.now - 1)

  /// Goes to the background for `seconds`, while author 0 posts `count` notes `step` apart, comes back and answers
  /// every fetch.
  static func away(_ driver: inout SyncDriver, for seconds: Int64, posts count: Int = 0, step: Int64 = 90) {
    driver.send(.background)
    driver.unix += seconds
    if count > 0 {
      driver.relayEvents[Fix.relayA, default: []] += Fix.notes(0, count: count, newest: driver.unix - 10, step: step)
    }
    driver.send(.foreground)
    Base.answer(&driver)
  }

  static func stored(_ driver: SyncDriver, in range: ClosedRange<Int64>) -> Int { Base.storedNotes(driver, in: range) }

  static func notes(_ driver: SyncDriver, in range: ClosedRange<Int64>) -> Int {
    Base.notes(driver).count { range.contains($0.createdAt) }
  }

  /// What the backfill stores for an absence: its bound, crossed by at most the page that reached it.
  static func isBounded(_ loaded: Int) -> Bool { loaded >= bound && loaded < bound + config.pageLimit }

  @Test func anAbsenceAtItsBoundLoadsNothingMoreAndEachLaterAbsenceHasItsOwn() {
    var driver = Base.afterEightHours(config: Self.config)
    Base.answer(&driver)
    let atBound = Self.stored(driver, in: Self.first)
    #expect(Self.isBounded(atBound - Base.resumed))
    #expect(Self.stored(driver, in: Self.first) < Self.notes(driver, in: Self.first))
    #expect(!driver.machine.absences.contains { $0.returned == Fix.now }, "the absence is done")

    for _ in 0..<3 { Self.away(&driver, for: 5) }
    #expect(Self.stored(driver, in: Self.first) == atBound, "short returns load nothing more of that absence")

    for _ in 0..<2 {
      let left = driver.unix
      driver.send(.background)
      driver.unix += Self.hour
      driver.relayEvents[Fix.relayA, default: []] += Fix.notes(0, count: 40, newest: driver.unix - 10, step: 90)
      driver.send(.foreground)
      Base.answer(&driver) { $0.isResuming }
      let own = left...(driver.unix - 1)
      let resumed = Self.stored(driver, in: own)
      Base.answer(&driver)
      #expect(Self.isBounded(Self.stored(driver, in: own) - resumed), "the hour's posts within its own bound")
      #expect(Self.stored(driver, in: own) < Self.notes(driver, in: own))
    }
    #expect(Self.stored(driver, in: Self.first) == atBound, "no later return loads the first absence")
  }

  @Test func aPausedBackfillGoesOnWithWhatIsLeftOfItsAbsence() {
    var driver = Base.afterEightHours(config: Self.config)
    Base.answer(&driver) { $0.isResuming }
    Base.answerNext(&driver)
    #expect(driver.machine.isBackfilling)

    driver.send(.background)
    #expect(!driver.machine.isBackfilling)
    #expect(driver.pending.isEmpty)
    let paused = Self.stored(driver, in: Self.first) - Base.resumed
    #expect(paused > 0 && paused < Self.bound)
    driver.unix += 600
    driver.send(.foreground)
    #expect(driver.machine.backfill?.returned == driver.unix)
    #expect(driver.machine.absences.map(\.returned) == [driver.unix, Fix.now], "the earlier absence is kept")
    #expect((driver.machine.absences.last?.stored ?? 0) >= paused, "with what it loaded")
    Base.answer(&driver)
    #expect(Self.isBounded(Self.stored(driver, in: Self.first) - Base.resumed), "what was left, not a new bound")
  }

  /// The first return on a metered path loaded nothing; thirty hours later, on a free path, the second absence loads
  /// its own bound of the day before its return, then the first absence its own.
  @Test func aLongSecondAbsenceHasItsOwnBoundOverItsOwnSeconds() {
    var driver = Base.afterEightHours(config: Self.config, metered: true)
    Base.answer(&driver)
    #expect(driver.stored.count == Base.resumed)
    driver.send(.background)
    driver.unix += 30 * Self.hour
    driver.relayEvents[Fix.relayA, default: []] += Fix.notes(0, count: 600, newest: driver.unix - 10, step: 180)
    driver.send(.meteredPath(false))
    driver.send(.foreground)
    let second = (driver.unix - 24 * Self.hour)...(driver.unix - 1)
    #expect(driver.machine.absences.map(\.span) == [second, (Fix.now - 24 * Self.hour)...(Fix.now - 1)])
    Base.answer(&driver) { $0.isResuming }
    let resumed = Self.stored(driver, in: second)
    Base.answer(&driver)
    #expect(Self.isBounded(Self.stored(driver, in: second) - resumed))
    #expect(Self.isBounded(Self.stored(driver, in: Self.first) - Base.resumed), "the first absence's own bound")
    #expect(Self.stored(driver, in: Fix.now...(second.lowerBound - 1)) == 0, "seconds of neither absence")
  }

  /// A newer discovery result adds an author on the relay while the backfill pages it: the plan stops the range, and
  /// the range loads again after the new plan's resume.
  @Test func aRangeANewPlanStopsLoadsAfterTheNewResume() {
    var driver = Base.afterEightHours()
    let notes = Base.notes(driver)
    Base.answer(&driver) { $0.isResuming }
    Base.answerNext(&driver)
    #expect(driver.machine.isBackfilling)
    let row = driver.machine.backfill?.running

    driver.relayEvents[Fix.relayA, default: []] += Fix.notes(1, count: 20, newest: Fix.now - 10, step: 180)
    let table = [0: [Fix.relayA], 1: [Fix.relayA]]
    driver.send(
      .routesChanged(
        SyncRoutes(
          follows: [Fix.authors[0].publicKey, Fix.authors[1].publicKey], routes: Fix.routes(table), ownReadRelays: [],
          coverage: CoverageSnapshot(kinds: SyncConfig().kinds))))
    #expect(!driver.machine.isBackfilling)
    #expect(driver.machine.isResuming)
    #expect(row != nil)
    Base.answer(&driver)
    #expect(notes.allSatisfy { driver.stored.contains($0.id) }, "the absence of author 0 loads in full")
  }

  /// The writes of the coverage the backfill paged in the older half of the absence fail: its gap row stays, is not
  /// paged again on that return, and is on the next.
  @Test func aFailedCoverageWriteIsLoadedAgainOnTheNextReturnOnly() {
    var driver = Base.afterEightHours()
    let older = (Fix.now - 8 * Self.hour)...(Fix.now - 4 * Self.hour)
    driver.failsCoverage = { $0.since <= older.upperBound }
    Base.answer(&driver)
    #expect(driver.machine.backfill == nil, "the return is loaded")
    #expect(Base.rows(driver).contains { $0.overlaps(older) }, "the row whose writes failed stays")
    let asked = driver.commands.count

    driver.failsCoverage = { _ in false }
    Self.away(&driver, for: 600)
    #expect(driver.machine.unconfirmedPaged.isEmpty)
    #expect(!Base.rows(driver).contains { $0.overlaps(older) }, "the next return loads it again")
    #expect(driver.commands.count > asked)
  }
}
