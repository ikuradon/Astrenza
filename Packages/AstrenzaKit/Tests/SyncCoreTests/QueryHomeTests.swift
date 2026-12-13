import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// The query layer beside the home timeline (decision 0005, section 2): what a query claims reaches Home only as
/// coverage that shrinks its gaps, and never moves the floor its gaps count from.
struct QueryHomeTests {
  typealias Fix = SyncFixtures
  typealias Query = QueryFixtures

  /// A query reads relay B, which the home sync does not route, and claims it; a newer discovery result then routes the
  /// author to B with B's coverage as the store has it now. The floor holds what B's store held before the run (the
  /// query's loaded coverage), never this run's claim.
  @Test func aRelayAQueryReadKeepsTheFloorWhenALaterDiscoveryAddsIt() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 30)
    driver.relayEvents[Fix.relayB] = Fix.notes(0, count: 30)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let old = (Fix.now - 9 * 3600)...(Fix.now - 8 * 3600)
    var loaded = ShapeCoverage()
    let shape = Filter(authors: [Query.alice.publicKey], kinds: Query.kinds).shape
    loaded.record(CoverageInterval(relay: Fix.relayB, shape: shape, since: old.lowerBound, until: old.upperBound))
    driver.autoAnswer = false
    Query.start(&driver, 1, Query.spec(since: Fix.now - 3600), lists: Query.lists([Fix.relayB]), coverage: loaded)
    // Only the floor takes the query's coverage: it may predate a retention, so the coverage claims are judged
    // against must not hold it.
    #expect(driver.machine.coverage.covered(Query.alice.publicKey, on: Fix.relayB).isEmpty)
    while let id = driver.pending.keys.min(by: { $0.description < $1.description }) { driver.answer(id) }
    #expect(Query.ended(driver) == .complete)
    #expect(driver.recorded.contains { $0.relay == Fix.relayB }, "the query did not claim on relay B")
    let reloaded = SyncMachineLongAbsenceTests.reloaded(driver, Fix.relayB)
    driver.send(.routesChanged(SyncMachineLongAbsenceTests.routes([0: [Fix.relayA, Fix.relayB]], coverage: reloaded)))
    #expect(driver.machine.storedCoverage.covered(Query.alice.publicKey, on: Fix.relayB) == [old])
  }

  /// The same before the home sync starts: a query reads relay B first, then the start (whose coverage does not hold
  /// B), then a newer discovery result routes the author to B with B's coverage holding the query's claim. B counts as
  /// loaded from the start on, with the coverage the query was given.
  @Test func aRelayAQueryReadBeforeTheStartKeepsTheFloor() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayB] = Fix.notes(0, count: 30)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    let old = (Fix.now - 9 * 3600)...(Fix.now - 8 * 3600)
    let shape = Filter(authors: [Query.alice.publicKey], kinds: Query.kinds).shape
    var loaded = ShapeCoverage()
    loaded.record(CoverageInterval(relay: Fix.relayB, shape: shape, since: old.lowerBound, until: old.upperBound))
    Query.start(&driver, 1, Query.spec(since: Fix.now - 3600), lists: Query.lists([Fix.relayB]), coverage: loaded)
    #expect(Query.ended(driver) == .complete)
    let claims = driver.recorded.filter { $0.relay == Fix.relayB }
    #expect(!claims.isEmpty, "the query did not claim on relay B")
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    var stored = CoverageSnapshot(kinds: Query.kinds)
    for claim in claims + [
      CoverageInterval(relay: Fix.relayB, shape: shape, since: old.lowerBound, until: old.upperBound)
    ] {
      stored.record(claim)
    }
    driver.send(.routesChanged(SyncMachineLongAbsenceTests.routes([0: [Fix.relayA, Fix.relayB]], coverage: stored)))
    #expect(driver.machine.storedCoverage.covered(Query.alice.publicKey, on: Fix.relayB) == [old])
  }

  /// A confirmed query claim of a followed author's home shape fills that author's home gap: the home gaps only shrink,
  /// and the floor the run started with (`storedCoverage`) does not move.
  @Test func aConfirmedQueryClaimOnlyShrinksHomeGaps() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 400, step: 30)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let shape = Filter(authors: [Query.alice.publicKey], kinds: Query.kinds).shape
    var stored = CoverageSnapshot(kinds: Query.kinds)
    stored.record(CoverageInterval(relay: Fix.relayA, shape: shape, since: Fix.now - 9000, until: Fix.now - 8000))
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: stored)))
    let before = driver.machine.homeGaps(unixNow: driver.unix)
    let floor = driver.machine.storedCoverage
    let hole = try #require(before.missing[Query.alice.publicKey]?.first, "no home gap below the window")
    var coverage = ShapeCoverage()
    for range in driver.machine.coverage.covered(Query.alice.publicKey, on: Fix.relayA) {
      coverage.record(
        CoverageInterval(relay: Fix.relayA, shape: shape, since: range.lowerBound, until: range.upperBound))
    }
    Query.start(&driver, 1, Query.spec(since: hole.lowerBound), coverage: coverage)
    #expect(Query.ended(driver) == .complete)
    let after = driver.machine.homeGaps(unixNow: driver.unix)
    #expect(after.missing[Query.alice.publicKey] == nil, "the query did not fill the home gap")
    for (author, ranges) in after.missing {
      let grown = ranges.flatMap { GapReport.subtract(before.missing[author] ?? [], from: $0) }
      #expect(grown.isEmpty, "a home gap grew for \(author)")
    }
    #expect(driver.machine.storedCoverage == floor, "the floor moved")
    #expect(Query.unsound(driver).isEmpty)
  }
}
