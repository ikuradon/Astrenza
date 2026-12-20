import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// Inside a fill's running range (decision 0002, "Gap load"): every request the range sends, a planner part's first, a
/// next page or a confirmation, is checked against the fill's coverage when it goes out, as the queue checks a waiting
/// piece. Authors covered meanwhile are dropped, a part with none left is skipped, and what is dropped claims only
/// what its pages that ended with EOSE proved.
struct SyncMachineGapFillPartRecheckTests {
  typealias Fix = SyncFixtures
  typealias Absence = SyncMachineLongAbsenceTests
  typealias Pieces = SyncMachineGapFillPiecesTests

  static let finish: [ChunkEnd] = [.eose(hints: [.finish])]

  /// One open relay whose messages hold three authors' REQ at most, the resume left unanswered.
  static func driver(
    _ authors: Range<Int>, covered: [Absence.Covered], config: SyncConfig = Fix.config,
    mutant: GapFillMutant? = nil
  ) -> SyncDriver {
    var driver = SyncDriver(config: config)
    driver.machine.fillMutant = mutant
    driver.autoAnswer = false
    driver.send(
      .relayStatus(Fix.relayA, SyncDriver.status(.open, information: RelayInformation(maxMessageLength: 400))))
    let table = Dictionary(uniqueKeysWithValues: authors.map { ($0, [Fix.relayA]) })
    driver.send(.start(Fix.setup(table, coverage: Absence.coverage(covered))))
    return driver
  }

  /// The pending requests of the gap fill's ranges, oldest first.
  static func fillPending(_ driver: SyncDriver) -> [RequestID] {
    driver.pending.keys.filter { id in
      guard case .page(let range, _)? = driver.machine.owners[id] else { return false }
      return driver.machine.ranges[range]?.purpose == .gap
    }
    .sorted {
      $0.description.count != $1.description.count
        ? $0.description.count < $1.description.count : $0.description < $1.description
    }
  }

  /// Answers every pending request that is not the fill's, with a `finish` hint, until none is left.
  static func answerTheRest(_ driver: inout SyncDriver) {
    let fill = Set(fillPending(driver))
    while let id = driver.pending.keys.filter({ !fill.contains($0) }).min(by: { $0.description < $1.description }) {
      driver.answer(id, ends: driver.pending[id]?.spec.filters.map { _ in .eose(hints: [.finish]) })
    }
  }

  // MARK: - A covered planner part

  /// Authors 0 to 4 covered the hour before the window and miss the window; author 5 covered the window and misses the
  /// hour before. The home gap's fill pages authors 0 to 4 in two planner parts, then author 5, under two pages. The
  /// resume confirms the window for authors 0 to 4 while the first part pages: the second part is not asked, and the
  /// last page goes to author 5, whose hole closes.
  @Test func aCoveredPlannerPartLeavesTheLastPageToTheMissingAuthor() throws {
    let rule = Self.coveredPartLeavesThePage(nil)
    #expect(rule.isEmpty, "\(rule)")
  }

  static func coveredPartLeavesThePage(_ mutant: GapFillMutant?) -> [String] {
    let now = Fix.now
    var config = Fix.config
    config.gapPages = 2
    var covered: [Absence.Covered] = (0..<5).map { .init($0, Fix.relayA, (now - 7200)...(now - 3601)) }
    covered += [.init(5, Fix.relayA, (now - 7201)...(now - 7201)), .init(5, Fix.relayA, (now - 3600)...now)]
    var driver = Self.driver(0..<6, covered: covered, config: config, mutant: mutant)
    let rows = Absence.rows(driver)
    guard rows.count == 1, let gap = rows.first else { return ["not one home gap: \(rows)"] }
    driver.send(.fillGap(GapFillRequest(gap.lowerBound...min(gap.upperBound, now - 1))))
    let fill = driver.machine.fills
    guard driver.machine.ranges.values.first(where: { $0.purpose == .gap })?.pager.pieces.count == 2,
      let first = Self.fillPending(driver).first
    else { return ["the window's piece is not paged in two planner parts"] }
    Self.answerTheRest(&driver)
    var problems: [String] = []
    if !Absence.rows(driver).allSatisfy({ $0.upperBound < now - 3600 }) {
      problems.append("the resume did not cover the window: \(Absence.rows(driver))")
    }
    let sent = driver.commands.count
    driver.answer(first, ends: Self.finish)
    while let id = Self.fillPending(driver).first { driver.answer(id, ends: Self.finish) }
    let asked = Pieces.fetches(driver, after: sent)
    if asked.contains(where: { fetch in (0..<5).contains { Pieces.names(fetch.1, $0) } }) {
      problems.append("a planner part of covered authors was asked")
    }
    if !asked.contains(where: { Pieces.names($0.1, 5) }) { problems.append("author 5 was not asked") }
    if !Absence.rows(driver).isEmpty { problems.append("a gap left: \(Absence.rows(driver))") }
    if driver.machine.gapStops.ends(of: fill)[Fix.relayA] != .complete {
      problems.append(
        "the relay's part ended \(String(describing: driver.machine.gapStops.ends(of: fill)[Fix.relayA]))")
    }
    return problems
  }

  /// Six authors miss the window, paged in two planner parts under the default page count. The resume confirms the
  /// window for all six while the first part pages: the second part asks nothing and claims nothing, and the fill
  /// completes.
  @Test func aPlannerPartTheResumeCoveredAsksNothing() throws {
    let now = Fix.now
    var driver = Self.driver(0..<6, covered: (0..<6).map { .init($0, Fix.relayA, (now - 7200)...(now - 3601)) })
    driver.send(.fillGap(GapFillRequest((now - 3600)...(now - 1))))
    let fill = driver.machine.fills
    let range = try #require(driver.machine.ranges.values.first { $0.purpose == .gap })
    try #require(range.pager.pieces.count == 2, "the piece is not paged in two planner parts")
    let second = Set(range.pager.pieces[1].filter.authors ?? [])
    let first = try #require(Self.fillPending(driver).first)
    Self.answerTheRest(&driver)
    try #require(Absence.rows(driver).isEmpty, "the resume did not cover the window")
    let sent = driver.commands.count
    driver.answer(first, ends: Self.finish)
    #expect(Pieces.fetches(driver, after: sent).isEmpty, "a covered planner part was asked")
    #expect(driver.machine.gapStops.ends(of: fill)[Fix.relayA] == .complete)
    let claimed = driver.recorded.filter { $0.until == now - 1 }
    #expect(
      !claimed.contains { !second.isDisjoint(with: $0.shape.authors ?? []) },
      "the part that asked nothing claimed its authors")
  }

  /// Six authors miss the window, paged in two planner parts of three. The window is confirmed for the second part's
  /// three authors alone while the first part pages: the second part asks nothing and claims nothing, and the fill
  /// completes.
  @Test func aLaterPlannerPartOfConfirmedAuthorsAsksNothing() throws {
    let now = Fix.now
    var driver = Self.driver(0..<6, covered: (0..<6).map { .init($0, Fix.relayA, (now - 7200)...(now - 3601)) })
    driver.send(.fillGap(GapFillRequest((now - 3600)...(now - 1))))
    let fill = driver.machine.fills
    let range = try #require(driver.machine.ranges.values.first { $0.purpose == .gap })
    try #require(range.pager.pieces.count == 2, "the piece is not paged in two planner parts")
    let second = range.pager.pieces[1].filter.authors ?? []
    let first = try #require(Self.fillPending(driver).first)
    let shape = Filter(authors: second, kinds: driver.machine.config.kinds).shape
    driver.send(.coverageRecorded(CoverageInterval(relay: Fix.relayA, shape: shape, since: now - 3600, until: now)))
    let sent = driver.commands.count
    driver.answer(first, ends: Self.finish)
    #expect(Pieces.fetches(driver, after: sent).isEmpty, "a planner part of confirmed authors was asked")
    #expect(driver.machine.gapStops.ends(of: fill)[Fix.relayA] == .complete)
    let claimed = driver.recorded.filter { $0.until == now - 1 }
    #expect(
      !claimed.contains { !Set(second).isDisjoint(with: $0.shape.authors ?? []) },
      "the part that asked nothing claimed its authors")
  }

  // MARK: - A confirmation

  /// One author misses the window. The resume confirms it while the fill's first page is out; that page comes back empty
  /// without a hint: no confirmation is asked over a stretch the coverage holds, and the fill completes.
  @Test func noConfirmationIsAskedOverACoveredStretch() throws {
    let now = Fix.now
    var driver = Self.driver(0..<1, covered: [.init(0, Fix.relayA, (now - 7200)...(now - 3601))])
    driver.send(.fillGap(GapFillRequest((now - 3600)...(now - 1))))
    let fill = driver.machine.fills
    let first = try #require(Self.fillPending(driver).first)
    Self.answerTheRest(&driver)
    try #require(Absence.rows(driver).isEmpty, "the resume did not cover the window")
    let sent = driver.commands.count
    driver.answer(first, ends: [.eose(hints: nil)])
    #expect(Pieces.fetches(driver, after: sent).isEmpty, "a confirmation was asked over a covered stretch")
    #expect(driver.machine.gapStops.ends(of: fill)[Fix.relayA] == .complete)
    #expect(driver.machine.ranges.isEmpty && driver.machine.fillQueues.isEmpty)
  }

  // MARK: - A next page

  /// Authors 0 and 1 page the window in one planner part. Author 0's resume confirms the window after the part's first
  /// pages: the next page asks author 1 alone, author 1 is claimed over all of the window, and author 0 at most above
  /// the oldest post its pages fetched, the part its own pages proved.
  @Test func aNextPageAsksOnlyTheAuthorsStillMissing() throws {
    let now = Fix.now
    var driver = Self.driver(
      0..<2,
      covered: [.init(0, Fix.relayA, (now - 7200)...(now - 5401)), .init(1, Fix.relayA, (now - 7200)...(now - 3601))])
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 18, step: 200) + Fix.notes(1, count: 18, step: 200)
    driver.send(.fillGap(GapFillRequest((now - 3600)...(now - 1))))
    let range = try #require(driver.machine.ranges.values.first { $0.purpose == .gap })
    try #require(range.pager.pieces.count == 1)
    let page = try #require(Self.fillPending(driver).first)
    driver.answer(page)
    let resume = try #require(
      driver.pending.keys.first { id in
        !Self.fillPending(driver).contains(id)
          && driver.pending[id]?.spec.filters.allSatisfy { Pieces.names($0, 0) && !Pieces.names($0, 1) } == true
      }, "no resume of author 0 alone")
    driver.answer(resume, ends: Self.finish)
    try #require(Absence.missing(driver, 0).isEmpty, "the resume did not cover author 0")
    let sent = driver.commands.count
    while let id = Self.fillPending(driver).first { driver.answer(id) }
    let asked = Pieces.fetches(driver, after: sent)
    #expect(!asked.isEmpty, "the part's next page was not asked")
    #expect(asked.allSatisfy { !Pieces.names($0.1, 0) && Pieces.names($0.1, 1) }, "author 0 asked again")
    let claimed = driver.recorded.filter { $0.until == now - 1 }
    let author0 = Fix.authors[0].publicKey
    let author1 = Fix.authors[1].publicKey
    #expect(claimed.contains { $0.since == now - 3600 && $0.shape.authors == [author1] }, "author 1 not claimed")
    #expect(
      claimed.filter { $0.shape.authors?.contains(author0) == true }.allSatisfy { $0.since > now - 3600 },
      "author 0 claimed below what its pages fetched")
    #expect(Absence.rows(driver).isEmpty, "a gap left: \(Absence.rows(driver))")
  }
}
