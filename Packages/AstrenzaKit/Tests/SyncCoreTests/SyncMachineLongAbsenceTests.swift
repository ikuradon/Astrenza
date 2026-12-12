import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// A launch after an absence longer than the initial window: each author's gaps count from where that author's stored
/// coverage ends on its route relays, back to at most `gapReach` before the start, so the older part of the absence is
/// a gap row too instead of a hole nothing marks.
struct SyncMachineLongAbsenceTests {
  typealias Fix = SyncFixtures

  static let reach: Int64 = 7 * 86_400

  static func shape(_ author: Int) -> FilterShape {
    Filter(authors: [Fix.authors[author].publicKey], kinds: SyncConfig().kinds).shape
  }

  struct Covered {
    let author: Int
    let relay: RelayURL
    let range: ClosedRange<Int64>

    init(_ author: Int, _ relay: RelayURL, _ range: ClosedRange<Int64>) {
      self.author = author
      self.relay = relay
      self.range = range
    }
  }

  static func coverage(_ entries: [Covered]) -> CoverageSnapshot {
    var snapshot = CoverageSnapshot(kinds: SyncConfig().kinds)
    for entry in entries {
      snapshot.record(
        CoverageInterval(
          relay: entry.relay, shape: shape(entry.author), since: entry.range.lowerBound,
          until: entry.range.upperBound))
    }
    return snapshot
  }

  static func answerAll(_ driver: inout SyncDriver) {
    while let id = driver.pending.keys.min(by: { $0.description < $1.description }) { driver.answer(id) }
  }

  static func rows(_ driver: SyncDriver) -> [ClosedRange<Int64>] {
    driver.machine.homeGaps(unixNow: driver.unix + 1).rows
  }

  static func missing(_ driver: SyncDriver, _ author: Int) -> [ClosedRange<Int64>] {
    driver.machine.homeGaps(unixNow: driver.unix + 1).missing[Fix.authors[author].publicKey] ?? []
  }

  /// Author 0 on relay A, its coverage ending three hours ago (the window is one hour), and sixty notes since, more
  /// than the resume's two pages fetch.
  static func relaunch(
    coveredUntil left: Int64, since: Int64? = nil, config: SyncConfig = Fix.config
  ) -> (SyncDriver, [Event]) {
    var driver = SyncDriver(config: config)
    let notes = Fix.notes(0, count: 60, newest: Fix.now - 10, step: 180)
    driver.relayEvents[Fix.relayA] = notes
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let coverage = Self.coverage([Covered(0, Fix.relayA, (since ?? left - 3600)...left)])
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: coverage)))
    answerAll(&driver)
    return (driver, notes)
  }

  /// The gap rows with these lower bounds over the coverage the machine holds, up to now.
  static func rows(_ driver: SyncDriver, lowerBounds: [PublicKey: Int64]) -> [ClosedRange<Int64>] {
    let machine = driver.machine
    return GapReport.compute(
      plan: machine.plan, routes: machine.routes, coverage: machine.coverage,
      window: machine.windowStart...driver.unix, lowerBounds: lowerBounds
    ).rows
  }

  /// Notes newer than `left` the rows leave silent: neither stored nor inside a gap row.
  static func silent(_ rows: [ClosedRange<Int64>], _ notes: [Event], after left: Int64, _ driver: SyncDriver) -> [Event]
  {
    notes.filter { note in
      note.createdAt > left && !driver.stored.contains(note.id) && !rows.contains { $0.contains(note.createdAt) }
    }
  }

  /// The checks the tests below rely on reject each wrong lower bound: one above the stored coverage's end (the window's
  /// start, or a little higher) leaves notes of the absence silent, one without the reach goes below it.
  @Test func wrongLowerBoundsFailTheChecks() {
    let left = Fix.now - 3 * 3600
    let (driver, notes) = Self.relaunch(coveredUntil: left)
    let bounds = driver.machine.gapLowerBounds()
    #expect(Self.silent(Self.rows(driver, lowerBounds: bounds), notes, after: left, driver).isEmpty)
    #expect(!Self.silent(Self.rows(driver, lowerBounds: [:]), notes, after: left, driver).isEmpty, "the window start")
    let higher = bounds.mapValues { $0 + 600 }
    #expect(!Self.silent(Self.rows(driver, lowerBounds: higher), notes, after: left, driver).isEmpty, "above the end")

    let (far, _) = Self.relaunch(coveredUntil: Fix.now - 10 * 86_400)
    let reach = far.machine.reachStart
    #expect(Self.rows(far, lowerBounds: far.machine.gapLowerBounds()).first?.lowerBound == reach)
    let uncapped = [Fix.authors[0].publicKey: Fix.now - 10 * 86_400 + 1]
    #expect((Self.rows(far, lowerBounds: uncapped).first?.lowerBound ?? .max) < reach, "below the reach")
  }

  @Test func aRelaunchAfterALongAbsenceMarksTheWholeAbsence() {
    let left = Fix.now - 3 * 3600
    let (driver, notes) = Self.relaunch(coveredUntil: left)
    #expect(!driver.submitted(.fetch).isEmpty)
    let rows = Self.rows(driver)
    let covered = ClosedRange.merged(driver.machine.coverage.covered(Fix.authors[0].publicKey, on: Fix.relayA))
    let silent = notes.filter { note in
      note.createdAt > left && !rows.contains { $0.contains(note.createdAt) }
        && !covered.contains { $0.contains(note.createdAt) }
    }
    #expect(silent.isEmpty, "\(silent.count) notes of the absence are neither fetched nor in a gap row; rows \(rows)")
  }

  /// The row starts one second above the stored coverage: not lower (a range the relay already gave), not higher (the
  /// window's start, or the top the resume just fetched).
  @Test func theGapStartsJustAboveTheStoredCoverage() throws {
    let left = Fix.now - 3 * 3600
    let (driver, _) = Self.relaunch(coveredUntil: left)
    let fetched = try #require(driver.recorded.first)
    #expect(driver.machine.windowStart == Fix.now - 3600)
    #expect(Self.rows(driver) == [(left + 1)...(fetched.since - 1)])
  }

  @Test func anAbsenceLongerThanTheReachStopsThere() {
    #expect(SyncConfig().gapReach == Self.reach)
    let (driver, _) = Self.relaunch(coveredUntil: Fix.now - 10 * 86_400)
    #expect(Self.rows(driver).first?.lowerBound == Fix.now - Self.reach)
  }

  /// Coverage inside the window only: the row starts at the window's start, so the time below that coverage is a gap
  /// too.
  @Test func coverageEndingInsideTheWindowKeepsTheWindowStart() {
    let (driver, _) = Self.relaunch(coveredUntil: Fix.now - 1800, since: Fix.now - 2400)
    #expect(Self.rows(driver).first?.lowerBound == driver.machine.windowStart)
  }

  /// The relay's stored coverage as a newer discovery result carries it (what the store holds now).
  static func routes(_ table: [Int: [RelayURL]], coverage: CoverageSnapshot) -> SyncRoutes {
    SyncRoutes(
      follows: table.keys.sorted().map { Fix.authors[$0].publicKey }, routes: Fix.routes(table), ownReadRelays: [],
      coverage: coverage)
  }

  /// A newer discovery result adds relay B, whose stored coverage ends three hours ago: the author's gaps start there.
  @Test func aRelayANewerDiscoveryAddsMovesTheStart() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    #expect(Self.rows(driver).first?.lowerBound == driver.machine.windowStart)
    let left = Fix.now - 3 * 3600
    let stored = Self.coverage([Covered(0, Fix.relayB, (left - 3600)...left)])
    driver.send(.routesChanged(Self.routes([0: [Fix.relayA, Fix.relayB]], coverage: stored)))
    #expect(Self.rows(driver).first?.lowerBound == left + 1)
  }

  /// The stored coverage of `relay` as the machine holds it now, as the store would hand it over again.
  static func reloaded(_ driver: SyncDriver, _ relay: RelayURL) -> CoverageSnapshot {
    var snapshot = CoverageSnapshot(kinds: SyncConfig().kinds)
    for range in driver.machine.coverage.covered(Fix.authors[0].publicKey, on: relay) {
      snapshot.record(
        CoverageInterval(relay: relay, shape: Self.shape(0), since: range.lowerBound, until: range.upperBound))
    }
    return snapshot
  }

  /// Relay B, added by a newer discovery result with old coverage, pages this run, is dropped and added again: its
  /// coverage loaded the second time holds this run's pages, which must not lift the start.
  @Test func aRelayAddedLaterThenDroppedAndAddedAgainKeepsTheStart() {
    var driver = SyncDriver()
    let left = Fix.now - 3 * 3600
    driver.relayEvents[Fix.relayB] = Fix.notes(0, count: 60, newest: Fix.now - 10, step: 180)
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let stored = Self.coverage([Covered(0, Fix.relayB, (left - 3600)...left)])
    driver.send(.routesChanged(Self.routes([0: [Fix.relayB]], coverage: stored)))
    Self.answerAll(&driver)
    #expect(Self.rows(driver).first?.lowerBound == left + 1)
    driver.send(.routesChanged(Self.routes([0: [Fix.relayA]], coverage: CoverageSnapshot(kinds: SyncConfig().kinds))))
    let again = Self.reloaded(driver, Fix.relayB)
    #expect(again.covered(Fix.authors[0].publicKey, on: Fix.relayB).last?.upperBound ?? 0 > left)
    driver.send(.routesChanged(Self.routes([0: [Fix.relayB]], coverage: again)))
    Self.answerAll(&driver)
    #expect(Self.rows(driver).first?.lowerBound == left + 1)
  }

  /// Routes on A (stored coverage ending three hours ago) and B (none): B pages this run, is dropped, and comes back
  /// with its coverage loaded again, which now holds those pages.
  @Test func aStartRelayWithoutStoredCoverageDroppedAndAddedAgainKeepsTheStart() {
    var driver = SyncDriver()
    let left = Fix.now - 3 * 3600
    let notes = Fix.notes(0, count: 60, newest: Fix.now - 10, step: 180)
    for relay in [Fix.relayA, Fix.relayB] {
      driver.relayEvents[relay] = notes
      driver.send(.relayStatus(relay, SyncDriver.status(.open)))
    }
    let stored = Self.coverage([Covered(0, Fix.relayA, (left - 3600)...left)])
    driver.send(.start(Fix.setup([0: [Fix.relayA, Fix.relayB]], coverage: stored)))
    Self.answerAll(&driver)
    #expect(Self.rows(driver).first?.lowerBound == left + 1)
    driver.send(.routesChanged(Self.routes([0: [Fix.relayA]], coverage: CoverageSnapshot(kinds: SyncConfig().kinds))))
    let again = Self.reloaded(driver, Fix.relayB)
    #expect(again.covered(Fix.authors[0].publicKey, on: Fix.relayB).last?.upperBound ?? 0 > left)
    driver.send(.routesChanged(Self.routes([0: [Fix.relayA, Fix.relayB]], coverage: again)))
    Self.answerAll(&driver)
    #expect(Self.rows(driver).first?.lowerBound == left + 1)
  }

  /// Own-relays mode: the author's route is A (stored coverage ending three hours ago) and B, the own read relays are B
  /// and C, so the author is also read from C, outside its route. C pages this run, is dropped, and comes back with its
  /// coverage loaded again, which now holds those pages.
  @Test func anOwnReadRelayOutsideTheRouteDroppedAndAddedAgainKeepsTheStart() {
    var config = Fix.config
    config.mode = .ownRelays
    var driver = SyncDriver(config: config)
    let left = Fix.now - 3 * 3600
    let notes = Fix.notes(0, count: 60, newest: Fix.now - 10, step: 180)
    for relay in [Fix.relayB, Fix.relayC] {
      driver.relayEvents[relay] = notes
      driver.send(.relayStatus(relay, SyncDriver.status(.open)))
    }
    let stored = Self.coverage([Covered(0, Fix.relayA, (left - 3600)...left)])
    var setup = Fix.setup([0: [Fix.relayA, Fix.relayB]], coverage: stored)
    setup.ownReadRelays = [Fix.relayB, Fix.relayC]
    driver.send(.start(setup))
    Self.answerAll(&driver)
    #expect(driver.machine.plan.relaysByAuthor[Fix.authors[0].publicKey] == [Fix.relayB, Fix.relayC])
    #expect(Self.rows(driver).first?.lowerBound == left + 1)
    var routes = Self.routes([0: [Fix.relayA, Fix.relayB]], coverage: CoverageSnapshot(kinds: SyncConfig().kinds))
    routes.ownReadRelays = [Fix.relayB]
    driver.send(.routesChanged(routes))
    let again = Self.reloaded(driver, Fix.relayC)
    #expect(again.covered(Fix.authors[0].publicKey, on: Fix.relayC).last?.upperBound ?? 0 > left)
    routes.ownReadRelays = [Fix.relayB, Fix.relayC]
    routes.coverage = again
    driver.send(.routesChanged(routes))
    Self.answerAll(&driver)
    #expect(Self.rows(driver).first?.lowerBound == left + 1)
  }

  /// The author moves to relay B and back to A in one run: A's coverage, loaded again, now holds this run's pages,
  /// which must not lift the start above the absence.
  @Test func aRelayDroppedAndAddedAgainKeepsTheStart() throws {
    let left = Fix.now - 3 * 3600
    var (driver, _) = Self.relaunch(coveredUntil: left)
    let before = try #require(Self.rows(driver).first)
    #expect(before.lowerBound == left + 1)
    driver.send(.routesChanged(Self.routes([0: [Fix.relayB]], coverage: CoverageSnapshot(kinds: SyncConfig().kinds))))
    Self.answerAll(&driver)
    let reloaded = Self.reloaded(driver, Fix.relayA)
    #expect(reloaded.covered(Fix.authors[0].publicKey, on: Fix.relayA).last?.upperBound ?? 0 > left)
    driver.send(.routesChanged(Self.routes([0: [Fix.relayA]], coverage: reloaded)))
    Self.answerAll(&driver)
    #expect(Self.rows(driver).first?.lowerBound == left + 1)
  }

  /// Each author by its own coverage: one without any keeps the window's start.
  @Test func eachAuthorCountsFromItsOwnCoverage() {
    var driver = SyncDriver()
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let coverage = Self.coverage([
      Covered(0, Fix.relayA, (Fix.now - 5 * 3600)...(Fix.now - 3 * 3600)),
      Covered(1, Fix.relayA, (Fix.now - 5 * 3600)...(Fix.now - 2 * 3600)),
    ])
    driver.relayEvents[Fix.relayA] = (0..<3).flatMap { Fix.notes($0, count: 40, step: 300) }
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayA], 2: [Fix.relayA]], coverage: coverage)))
    Self.answerAll(&driver)
    #expect(Self.missing(driver, 0).first?.lowerBound == Fix.now - 3 * 3600 + 1)
    #expect(Self.missing(driver, 1).first?.lowerBound == Fix.now - 2 * 3600 + 1)
    #expect(Self.missing(driver, 2).first?.lowerBound == driver.machine.windowStart)
  }

  /// The newest coverage on any route relay is where the author's gaps start; a relay that is no route says nothing.
  @Test func theNewestCoverageOnARouteRelayCounts() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    let coverage = Self.coverage([
      Covered(0, Fix.relayA, (Fix.now - 6 * 3600)...(Fix.now - 5 * 3600)),
      Covered(0, Fix.relayB, (Fix.now - 3 * 3600)...(Fix.now - 2 * 3600)),
      Covered(0, Fix.relayC, (Fix.now - 7200)...(Fix.now - 1800)),
    ])
    driver.send(.start(Fix.setup([0: [Fix.relayA, Fix.relayB]], coverage: coverage)))
    #expect(Self.rows(driver) == [(Fix.now - 2 * 3600 + 1)...(Fix.now + 1)])
  }

  /// A week-long gap row loads within the gap pages' budget: the top it fetched is recorded, and the rest stays one row
  /// with the same oldest end (its id), tappable again.
  @Test func aWeekLongGapLoadsWithinItsPageBudget() throws {
    var config = Fix.config
    config.gapPages = 4
    var driver = SyncDriver(config: config)
    let left = Fix.now - 6 * 86_400
    let notes = Fix.notes(0, count: 400, newest: Fix.now - 10, step: 1200)
    driver.relayEvents[Fix.relayA] = notes
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(
      .start(Fix.setup([0: [Fix.relayA]], coverage: Self.coverage([Covered(0, Fix.relayA, (left - 60)...left)]))))
    Self.answerAll(&driver)
    let before = try #require(Self.rows(driver).first)
    #expect(before.lowerBound == left + 1)
    let fetches = driver.submitted(.fetch).count
    driver.send(.fillGap(before))
    Self.answerAll(&driver)
    #expect(driver.submitted(.fetch).count - fetches == config.gapPages)
    #expect(driver.machine.gapStops.stops(of: driver.machine.fills) == [.stalled(.pageBudget)])
    let after = Self.rows(driver)
    #expect(after.count == 1)
    #expect(after.first?.lowerBound == before.lowerBound)
    #expect((after.first?.upperBound ?? .max) < before.upperBound)
  }
}
