import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// Events the store did not write, for a query (decision 0002, "Query layer"): they cut what its ranges claim, and the
/// query says so when it ends.
struct QueryUnstoredTests {
  typealias Fix = SyncFixtures
  typealias Query = QueryFixtures

  /// A live event of the home stream that the store did not write, inside a query range still paging on the same
  /// relay: the range's claim stops above it, though no page of the range brought it.
  @Test func anUnstoredLiveEventCutsAQueryRangeOnItsRelay() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 30)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    driver.autoAnswer = false
    let before = driver.commands.count
    Query.start(&driver)
    let range = try #require(driver.machine.queries.ranges.values.first)
    let lost = Query.alice.sign(createdAt: range.until - 100, kind: 1, content: "a late copy the store lost")
    driver.send(.events(Fix.relayA, live, [lost], unstored: [lost.id]))
    while let id = driver.pending.keys.first { driver.answer(id) }
    let claims = driver.commands[before...].compactMap { command -> CoverageInterval? in
      if case .recordCompleted(let interval) = command, interval.shape == range.pager.filter.shape {
        interval
      } else {
        nil
      }
    }
    #expect(!claims.isEmpty, "the query claimed nothing")
    for claim in claims where claim.until >= lost.createdAt {
      #expect(claim.since > lost.createdAt, "\(claim) covers the event the store lost")
    }
    #expect(Query.ended(driver) == .partial([.unstored(Fix.relayA)]))
  }

  /// A range that completed with an event the store did not write claims only above it, and the query ends partial
  /// rather than complete.
  @Test func aCompletedRangeWithAnUnstoredEventEndsPartial() throws {
    var driver = Query.driver(notes: 30)
    let lost = try #require(driver.relayEvents[Fix.relayA]?[5])
    driver.unstored = [lost.id]
    Query.start(&driver)
    #expect(Query.ended(driver) == .partial([.unstored(Fix.relayA)]))
    #expect(Query.unsound(driver).isEmpty)
  }
}
