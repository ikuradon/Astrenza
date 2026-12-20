import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A background discovery shares the home sync's sessions (decision 0002, "Launch from the stored discovery
/// snapshot"): a discovery fetch that waits for a slot makes the live stream yield the slots it holds, as a page does,
/// and a session replaced for its role has its stream sent again and its ranges paged again.
struct SyncMachineSharedSessionTests {
  typealias Fix = SyncFixtures
  static let oneSlot = RelayInformation(maxSubscriptions: 1)

  /// A one-slot relay whose resume ended: its live stream holds the slot.
  static func streaming() throws -> (SyncDriver, RequestID) {
    var driver = SyncDriver()
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: oneSlot)))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    #expect(driver.machine.ranges.isEmpty, "the resume still pages")
    return (driver, live)
  }

  /// A discovery fetch waits on the one slot: the stream yields it, and goes out again once the fetch no longer waits.
  @Test func aWaitingDiscoveryFetchTakesTheStreamsOnlySlot() throws {
    var (driver, live) = try Self.streaming()
    let before = driver.commands.count
    driver.send(.slotWanted(Fix.relayA, true))
    #expect(driver.commands[before...].contains(.cancel(Fix.relayA, live)), "the stream kept the only slot")
    #expect(driver.machine.relays[Fix.relayA]?.live == nil)
    driver.send(.slotWanted(Fix.relayA, false))
    let again = try #require(driver.machine.relays[Fix.relayA]?.live, "the stream did not go out again")
    #expect(again != live)
  }

  /// While the fetch waits, a stream asked for again (a reconnect) waits too.
  @Test func aStreamAskedForWhileTheFetchWaitsWaits() throws {
    var (driver, _) = try Self.streaming()
    driver.send(.slotWanted(Fix.relayA, true))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.connecting, information: Self.oneSlot)))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: Self.oneSlot)))
    #expect(driver.machine.relays[Fix.relayA]?.live == nil, "the stream took the slot the fetch waits for")
  }

  /// A relay with slots to spare keeps its stream: the fetch fits beside it.
  @Test func aRelayWithSlotsToSpareKeepsItsStream() throws {
    var driver = SyncDriver()
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    let before = driver.commands.count
    driver.send(.slotWanted(Fix.relayA, true))
    #expect(!driver.commands[before...].contains(.cancel(Fix.relayA, live)))
    #expect(driver.machine.relays[Fix.relayA]?.live == live)
  }

  /// A stream that yields to one fetch after another leaves no gap row: the seconds it was away are paged each time
  /// it goes out again, however many fetches came before.
  @Test func aStreamThatYieldsToManyFetchesLeavesNoGap() throws {
    var (driver, _) = try Self.streaming()
    for round in 1...6 {
      driver.unix += 5
      driver.send(.slotWanted(Fix.relayA, true))
      #expect(driver.machine.relays[Fix.relayA]?.live == nil, "round \(round): the stream kept the slot")
      driver.unix += 5
      driver.send(.slotWanted(Fix.relayA, false))
      #expect(driver.machine.ranges.isEmpty)
      #expect(driver.machine.relays[Fix.relayA]?.live != nil, "round \(round): the stream did not go out again")
      #expect(SyncMachineLiveGapTests.rows(driver).isEmpty, "round \(round) left a gap row")
    }
  }

  /// Queries for another author on the one-slot relay, more of them than the follow-up budget: the stream yields to
  /// each, and the seconds it was away are paged each time it goes out again, so Home gets no gap row from them.
  @Test func aStreamThatYieldsToManyQueriesLeavesNoGap() throws {
    var (driver, _) = try Self.streaming()
    let other = Fix.authors[1]
    let lists = [other.sign(createdAt: 1_000, kind: 10_002, tags: [["r", Fix.relayA.string, "write"]], content: "")]
    for round in 1...(driver.machine.config.liveFollowUps + 3) {
      driver.unix += 1_200
      let spec = QuerySpec(authors: [other.publicKey], kinds: QueryFixtures.kinds, since: driver.unix - 100)
      driver.send(.query(.start(QueryID(round), spec, lists: lists, coverage: ShapeCoverage())))
      #expect(QueryFixtures.ended(driver, round) == .complete, "round \(round): the query did not end")
      #expect(driver.machine.ranges.isEmpty)
      #expect(driver.machine.relays[Fix.relayA]?.live != nil, "round \(round): the stream did not go out again")
      #expect(SyncMachineLiveGapTests.rows(driver).isEmpty, "round \(round) left a gap row")
    }
  }

  /// A query range made the one-slot relay's stream yield; retention is asked for, the relay's limits change under the
  /// range, so its restart waits for retention; the query is cancelled while retention runs. The stream must go out
  /// again: no range or held plan is left to bring it back.
  @Test func aQueryCancelledWhileItsRestartWaitsForRetentionGivesTheStreamBack() throws {
    var (driver, _) = try Self.streaming()
    driver.autoAnswer = false
    QueryFixtures.start(&driver)
    #expect(driver.machine.relays[Fix.relayA]?.live == nil, "the stream kept the only slot")
    driver.send(.requestRetention)
    let limited = RelayInformation(maxSubscriptions: 1, maxLimit: 2)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: limited)))
    driver.answer(try #require(driver.pending.keys.first))
    #expect(driver.machine.queries.held.count == 1, "the restart did not wait for retention")
    #expect(driver.commands.contains(.runRetention))
    driver.send(.query(.cancel(QueryID(1))))
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(driver.machine.queries.held.isEmpty && driver.machine.queries.ranges.isEmpty)
    #expect(driver.machine.relays[Fix.relayA]?.live != nil, "the stream did not go out again")
  }

  /// The relay's session was replaced: the stream goes out again under a new id, and the resume that paged there
  /// pages again from its start on the new session. Nothing reports the relay unreachable.
  @Test func aReplacedSessionPagesItsResumeAgainWithoutAStop() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    let before = try #require(driver.machine.ranges.values.first)
    let pages = Set(driver.machine.owners.keys.filter { $0 != live })
    #expect(!pages.isEmpty, "no page ran")
    driver.send(.sessionReplaced(Fix.relayA))
    let again = try #require(driver.machine.relays[Fix.relayA]?.live, "the stream did not go out again")
    #expect(again != live)
    #expect(pages.allSatisfy { driver.machine.owners[$0] == nil }, "a page of the old session still waits")
    let after = try #require(driver.machine.ranges.values.first, "the resume was not paged again")
    #expect(after.id != before.id && after.purpose == .resume)
    #expect(after.since == before.since && after.until == before.until)
    #expect(!driver.pending.keys.filter { !pages.contains($0) }.isEmpty, "no page went out on the new session")
    SyncMachineLiveGapTests.answerAll(&driver)
    #expect(!driver.reports.contains { if case .rangeStopped = $0 { true } else { false } }, "a stop was reported")
    #expect(driver.machine.ranges.isEmpty)
    #expect(SyncMachineLiveGapTests.rows(driver).isEmpty)
  }

  /// A gap fill paging on a session that is replaced goes on: its range pages again on the new session, and the fill
  /// ends without a stop once that range completes.
  @Test func aGapFillOnAReplacedSessionGoesOnAndCompletes() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 30)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let report = driver.machine.gaps(in: driver.machine.windowStart...driver.unix)
    let gap = try #require(report.missing[Fix.authors[0].publicKey]?.last, "no gap to fill")
    driver.autoAnswer = false
    driver.send(.fillGap(GapFillRequest(gap)))
    let fill = driver.machine.fills
    let before = try #require(driver.machine.ranges.values.first { $0.fills == [fill] })
    driver.send(.sessionReplaced(Fix.relayA))
    #expect(driver.machine.isFilling(fill), "the fill ended with the old session")
    let after = try #require(driver.machine.ranges.values.first { $0.fills == [fill] }, "the fill's range was dropped")
    #expect(after.id != before.id && after.since == before.since && after.until == before.until)
    SyncMachineLiveGapTests.answerAll(&driver)
    #expect(!driver.machine.isFilling(fill))
    #expect(driver.machine.gapStops.stops(of: fill).isEmpty, "the replaced session stopped the fill")
    #expect(driver.machine.gaps(in: gap).missing[Fix.authors[0].publicKey] == nil, "the gap was not filled")
  }
}
