import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// Gap fills over several taps, at both ends, under one page count and one time limit per relay, the backfill through
/// the same queue, and authors whose relays are all down (decision 0002, "Gaps", "Gap load").
struct SyncMachineGapFillEndsTests {
  typealias Fix = SyncFixtures
  typealias Absence = SyncMachineLongAbsenceTests
  typealias Pieces = SyncMachineGapFillPiecesTests
  typealias Coverage = SyncMachinePieceCoverageTests

  // MARK: - Taps go deeper

  /// A hole of four days on relay A, deeper than one fill's page count (50 pages of 5 here), and a second author on
  /// relay B, down but not degraded, so the gap row reaches now; a second goes by between the taps. Each tap pages
  /// below what the last one brought, until the hole is loaded. A fill over coverage without the live stream's time
  /// would start every tap again at now and bring nothing after the first.
  @Test func tapsOnADeepGap() throws {
    let left = Fix.now - 4 * 86_400
    var driver = SyncDriver()
    driver.autoAnswer = false
    let all = Fix.notes(0, count: 600, newest: Fix.now - 10, step: 600)
    driver.relayEvents[Fix.relayA] = all
    // The hole: above the stored coverage.
    let notes = all.filter { $0.createdAt > left }
    #expect(notes.count > 500)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    var waiting = SyncDriver.status(.waiting)
    waiting.failures = 1
    driver.send(.relayStatus(Fix.relayB, waiting))
    driver.send(
      .start(
        Fix.setup(
          [0: [Fix.relayA], 1: [Fix.relayB]],
          coverage: Absence.coverage([
            .init(0, Fix.relayA, (left - 3600)...left), .init(1, Fix.relayB, (left - 3600)...left),
          ]))))
    Pieces.answerAll(&driver, on: Fix.relayA)
    driver.unix += 600
    var brought: [Int] = []
    for _ in 1...4 {
      let row = try #require(Absence.rows(driver).last)
      #expect(row.upperBound >= driver.unix, "the row reaches now")
      let before = driver.stored
      driver.send(.fillGap(GapFillRequest(row)))
      Pieces.answerAll(&driver, on: Fix.relayA)
      brought.append(driver.stored.subtracting(before).count)
      driver.unix += 1
      if notes.allSatisfy({ driver.stored.contains($0.id) }) { break }
    }
    #expect(brought.count > 1 && brought.allSatisfy { $0 > 0 }, "\(brought)")
    #expect(notes.allSatisfy { driver.stored.contains($0.id) }, "\(brought)")
    #expect(Absence.missing(driver, 0).isEmpty)
  }

  // MARK: - Both ends

  /// The page count cuts an older-end slice: only what its pages ended with EOSE over is recorded, from the top of the
  /// slice down to just above the oldest post fetched; the slice's lower part stays a hole.
  @Test func aCutOlderSliceRecordsOnlyWhatItsPagesFetched() throws {
    var config = Fix.config
    config.gapPages = 3
    let slice = Pieces.range.lowerBound...(Pieces.range.lowerBound + 3600)
    var driver = Pieces.driver([0: [Fix.relayA]], config: config)
    driver.relayEvents[Fix.relayA] = Pieces.notes(0, step: 60)
    driver.send(.fillGap(GapFillRequest(Pieces.range, end: .older(span: 3600))))
    let fill = driver.machine.fills
    Pieces.answerAll(&driver, on: Fix.relayA)
    let fetched = (driver.relayEvents[Fix.relayA] ?? []).filter { driver.stored.contains($0.id) }
    let deepest = try #require(fetched.map(\.createdAt).min())
    #expect(fetched.allSatisfy { slice.contains($0.createdAt) })
    #expect(deepest > slice.lowerBound, "the budget cut the slice")
    #expect(driver.machine.gapStops.cut(of: fill))
    #expect(driver.recorded.map { $0.since...$0.until } == [(deepest + 1)...slice.upperBound])
    #expect(driver.machine.gaps(in: slice).missing[Fix.authors[0].publicKey] == [slice.lowerBound...deepest])
    let unsound = (driver.relayEvents[Fix.relayA] ?? []).filter { event in
      driver.recorded.contains { ($0.since...$0.until).contains(event.createdAt) } && !driver.stored.contains(event.id)
    }
    #expect(unsound.isEmpty)
  }

  /// The newer end asks the whole range up to now and stores every post missing in it; nothing below the range.
  @Test func theNewerEndLoadsTheWholeRange() {
    var driver = Pieces.driver([0: [Fix.relayA]])
    driver.relayEvents[Fix.relayA] = Pieces.notes(
      0, from: Pieces.range.upperBound, down: Pieces.range.lowerBound - 3600, step: 600)
    driver.send(.fillGap(GapFillRequest(Pieces.range)))
    let fill = driver.machine.fills
    Pieces.answerAll(&driver, on: Fix.relayA)
    #expect(driver.machine.gapStops.asked(of: fill) == Pieces.range)
    #expect(!driver.machine.gapStops.cut(of: fill))
    #expect(driver.machine.gapStops.ends(of: fill) == [Fix.relayA: .complete])
    let events = driver.relayEvents[Fix.relayA] ?? []
    #expect(events.filter { Pieces.range.contains($0.createdAt) }.allSatisfy { driver.stored.contains($0.id) })
    #expect(!events.contains { $0.createdAt < Pieces.range.lowerBound && driver.stored.contains($0.id) })
    #expect(Absence.missing(driver, 0).allSatisfy { !$0.overlaps(Pieces.range) })
  }

  /// Three pieces on relay A, 20 seconds going by between answers: every piece's time limit is the fill's on the relay,
  /// set when the first started; when it fires in the second piece, the third asks nothing.
  @Test func oneTimeLimitPerRelayPerFill() throws {
    var driver = Pieces.driver(
      [0: [Fix.relayA], 1: [Fix.relayA], 2: [Fix.relayA]],
      covered: [
        .init(1, Fix.relayA, (Pieces.range.upperBound - 1800)...Pieces.range.upperBound),
        .init(2, Fix.relayA, Pieces.middle...Pieces.range.upperBound),
      ])
    driver.relayEvents[Fix.relayA] = Pieces.notes(1, step: 60)
    let sent = driver.commands.count
    driver.send(.fillGap(GapFillRequest(Pieces.range)))
    let fill = driver.machine.fills
    var timers: Set<Instant> = []
    var fired = false
    while let id = driver.pending.filter({ $0.value.relay == Fix.relayA }).keys.min(by: {
      $0.description < $1.description
    }) {
      // Well inside the time limit: the second piece starts before it runs out, and its timer cuts it.
      let later = driver.now + .seconds(20)
      driver.now = later
      for command in driver.commands[sent...] {
        if case .scheduleTimer(.range, let at) = command { timers.insert(at) }
      }
      if driver.machine.ranges.values.contains(where: {
        Pieces.names($0.pager.filter, 1) && !Pieces.names($0.pager.filter, 2)
      }),
        !fired
      {
        let range = try #require(driver.machine.ranges.keys.first)
        fired = true
        driver.send(.timer(.range(range)))
        continue
      }
      driver.answer(id)
    }
    #expect(fired)
    #expect(timers.count == 1, "\(timers)")
    #expect(driver.machine.gapStops.ends(of: fill)[Fix.relayA] == .cutByTime)
    #expect(!Pieces.fetches(driver, after: sent).contains { Pieces.names($0.1, 2) }, "the third piece asked nothing")
  }

  /// The automatic backfill pages through the same queue: its pieces run one after another on a relay.
  @Test func theBackfillPagesItsPiecesOneAtATime() {
    var config = Fix.config
    config.initialWindow = 6 * 3600
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.send(.meteredPath(false))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 100, step: 200) + Fix.notes(1, count: 100, step: 200)
    driver.send(
      .start(
        Fix.setup(
          [0: [Fix.relayA], 1: [Fix.relayA]],
          coverage: Absence.coverage([.init(1, Fix.relayA, (Fix.now - 3 * 3600)...(Fix.now - 2 * 3600))]))))
    var most = 0
    var queued = false
    Pieces.answerAll(&driver, on: Fix.relayA) { driver in
      let fill = driver.machine.backfill?.fill
      let ranges = driver.machine.ranges.values.filter { fill != nil && $0.fills.contains(fill ?? 0) }
      queued = queued || ranges.contains { $0.queue != nil }
      most = max(most, ranges.count)
    }
    #expect(queued, "the backfill paged")
    #expect(most <= 1)
  }

  // MARK: - Unreachable authors

  /// Relay B fails until it is degraded: author 1, on B alone, is listed, not a gap. The cooldown ends and B is planned
  /// again but does not connect: still listed. B opens: author 1's missing time is a gap again.
  @Test func unreachableAuthorsAreListedUntilARelayConnects() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]])))
    let author = Fix.authors[1].publicKey
    #expect(driver.machine.homeGaps(unixNow: driver.unix).missing[author] != nil, "a gap while B is only down")
    for failures in 1...4 {
      var status = SyncDriver.status(.waiting)
      status.failures = failures
      driver.send(.relayStatus(Fix.relayB, status))
    }
    driver.send(.timer(.replan))
    #expect(driver.machine.plan.unrouted[author] == .unreachable)
    var report = driver.machine.homeGaps(unixNow: driver.unix)
    #expect(report.missing[author] == nil)
    #expect(report.listed[author] == .unreachable)
    #expect(report.unreachable[author] != nil)
    driver.send(.timer(.degraded(Fix.relayB)))
    driver.send(.timer(.replan))
    #expect(driver.machine.plan.relaysByAuthor[author] == [Fix.relayB], "planned again after the cooldown")
    report = driver.machine.homeGaps(unixNow: driver.unix)
    #expect(report.missing[author] == nil, "listed until B connects, not when the cooldown ends")
    #expect(report.listed[author] == .unreachable)
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    report = driver.machine.homeGaps(unixNow: driver.unix)
    #expect(report.listed[author] == nil)
    #expect(report.missing[author] != nil, "what is still missing is a gap again")
  }

  /// The page budget runs out in piece 0: piece 1 never sends a page, and its authors claim nothing (they stay gaps
  /// for the next tap), while piece 0's authors keep what their pages fetched.
  @Test func aCutPieceLeavesTheLaterPiecesUnasked() throws {
    var config = Fix.config
    config.gapPages = 2
    var (driver, range) = try Coverage.fill(config: config)
    driver.relayEvents[Fix.relayA] =
      Coverage.notes(range, piece: 0, step: 60) + Coverage.notes(range, piece: 1, step: 60)
    var before = try #require(driver.machine.ranges[range.id])
    while let id = Coverage.pending(driver, range, piece: 0) {
      before = try #require(driver.machine.ranges[range.id])
      driver.answer(id)
    }
    #expect(driver.machine.ranges.isEmpty)
    #expect(
      !driver.submitted(.fetch).contains {
        $0.1.filters.contains { Set($0.authors ?? []) == Coverage.pieceAuthors(range, 1) }
      })
    #expect(before.pager.pieces[1].pagesSent == 0)
    #expect(Set(driver.recorded.flatMap { $0.shape.authors ?? [] }) == Coverage.pieceAuthors(range, 0))
    let gaps = driver.machine.gaps(in: Coverage.older)
    for author in Coverage.pieceAuthors(range, 1) { #expect(gaps.missing[author] == [Coverage.older]) }
    #expect(Coverage.unsound(driver.recorded, driver).isEmpty)
  }
}
