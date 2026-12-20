import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// Review r1 of the sync machine, the range findings: partial coverage (F1), delta resumes (F10), subscription slots
/// and time limits (F2). Each test failed before its fix.
struct SyncMachineReviewRangeTests {
  typealias Fix = SyncFixtures

  // MARK: - F1

  static let previous = (Fix.now - 2000)...(Fix.now - 1000)

  /// A resume with forty notes over the gap since the previous coverage: two pages of five, then the page budget.
  static func busyResume(_ config: SyncConfig = Fix.config) -> SyncDriver {
    var driver = SyncDriver(config: config)
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 40, step: 20)
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: SyncMachineTests.coverage(Fix.relayA, [0], previous))))
    return driver
  }

  static func gapReports(_ driver: SyncDriver) -> [ClosedRange<Int64>] {
    driver.reports.compactMap { if case .resumed(_, .gap(let range)) = $0 { range } else { nil } }
  }

  @Test func aResumeOutOfPagesRecordsWhatItFetchedAndReportsTheGapTheCoverageShows() {
    let driver = Self.busyResume()
    // Pages of five from now - 10, the second from its oldest second down: the oldest fetched is now - 170.
    let oldest = Fix.now - 170
    #expect(driver.recorded.map { $0.since...$0.until } == [(oldest + 1)...Fix.now])
    #expect(Self.gapReports(driver) == [(Self.previous.upperBound + 1)...oldest])
    #expect(driver.machine.gaps(in: Self.previous.lowerBound...Fix.now).rows == Self.gapReports(driver))
  }

  @Test func theNextResumeAndTheLiveStreamStartAboveWhatWasFetched() {
    var driver = Self.busyResume()
    driver.autoAnswer = false
    driver.unix += 600
    driver.send(.background)
    driver.send(.foreground)
    let page = driver.submitted(.fetch).last?.1.filters.first
    #expect(page?.since == Fix.now + 1, "the resume starts above the recorded top")
    #expect(driver.submitted(.stream).last?.1.filters.first?.since == Fix.now - 60)
  }

  @Test func eachGapFillShrinksTheGap() {
    var config = Fix.config
    config.gapPages = 1
    var driver = Self.busyResume(config)
    let window = Self.previous.lowerBound...Fix.now
    var rows = driver.machine.gaps(in: window).rows
    for _ in 0..<3 {
      driver.send(.fillGap(GapFillRequest(window)))
      let after = driver.machine.gaps(in: window).rows
      #expect(after.count == 1 && after.first?.lowerBound == rows.first?.lowerBound)
      #expect((after.first?.upperBound ?? .max) < (rows.first?.upperBound ?? .min), "\(rows) -> \(after)")
      rows = after
    }
  }

  /// A gap fill that stops in the middle (the relay goes away or goes silent, or the app goes to the background) keeps
  /// the pages that ended with EOSE: their top is recorded and the gap shrinks to the rest (decision 0002, "Gap load").
  /// Before, nothing was recorded and the next tap fetched the same pages again.
  @Test(arguments: [GapStop.interrupted, .timedOut, .background])
  func aGapFillThatStopsMidwayKeepsWhatItFetched(_ stop: GapStop) throws {
    var driver = Self.busyResume()
    let window = Self.previous.lowerBound...Fix.now
    let before = try #require(driver.machine.gaps(in: window).rows.first)
    let recordedBefore = driver.recorded.count
    driver.autoAnswer = false
    driver.send(.fillGap(GapFillRequest(window)))
    let first = try #require(driver.pending.keys.first)
    driver.answer(first)
    let second = try #require(driver.pending.keys.first, "the fill did not ask for a second page")
    switch stop {
    case .interrupted: driver.answer(second, ends: [.interrupted])
    case .timedOut: driver.answer(second, ends: [.timedOut])
    case .background: driver.send(.background)
    }
    #expect(driver.machine.ranges.isEmpty)
    let fill = Array(driver.recorded.dropFirst(recordedBefore))
    #expect(fill.count == 1 && fill.first?.until == before.upperBound, "\(fill)")
    let after = try #require(driver.machine.gaps(in: window).rows.first)
    #expect(after.lowerBound == before.lowerBound && after.upperBound < before.upperBound, "\(before) -> \(after)")
  }

  /// A refused page keeps the conservative rule: nothing of the fill is recorded.
  @Test func aRefusedGapFillRecordsNothing() throws {
    var driver = Self.busyResume()
    let window = Self.previous.lowerBound...Fix.now
    let recordedBefore = driver.recorded.count
    driver.autoAnswer = false
    driver.send(.fillGap(GapFillRequest(window)))
    driver.answer(try #require(driver.pending.keys.first))
    driver.answer(try #require(driver.pending.keys.first), ends: [.refused("blocked")])
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.recorded.count == recordedBefore)
  }

  enum GapStop: Sendable { case interrupted, timedOut, background }

  /// Only piece 0 answers: its authors record the top it fetched, and the authors of the pieces that never answered
  /// claim nothing.
  @Test func aPieceThatNeverAnsweredClaimsNothingForItsAuthors() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    let authors = [0, 1, 2, 3]
    for author in authors { driver.relayEvents[Fix.relayA, default: []] += Fix.notes(author, count: 20, step: 20) }
    driver.send(
      .relayStatus(Fix.relayA, SyncDriver.status(.open, information: RelayInformation(maxMessageLength: 260))))
    var table: [Int: [RelayURL]] = [:]
    for author in authors { table[author] = [Fix.relayA] }
    driver.send(.start(Fix.setup(table)))
    let range = try #require(driver.machine.ranges.values.first)
    #expect(range.pager.pieces.count >= 2)
    // Only piece 0 is answered, until it runs out of pages; the others never answer.
    while let id = driver.pending.keys.first(where: { driver.machine.owners[$0] == .page(range: range.id, piece: 0) }) {
      driver.answer(id)
    }
    #expect(driver.machine.ranges.isEmpty)
    let answered = Set(range.pager.pieces[0].filter.authors ?? [])
    #expect(!answered.isEmpty)
    #expect(!driver.recorded.isEmpty)
    #expect(Set(driver.recorded.flatMap { $0.shape.authors ?? [] }) == answered, "\(driver.recorded)")
    #expect(Self.gapReports(driver) == [(Fix.now - 3600)...Fix.now])
    let gaps = driver.machine.gaps(in: (Fix.now - 3600)...Fix.now)
    for author in authors.map({ Fix.authors[$0].publicKey }) where !answered.contains(author) {
      #expect(gaps.missing[author] == [(Fix.now - 3600)...Fix.now])
    }
  }

  // MARK: - F10

  static func coverage(_ table: [Int: ClosedRange<Int64>]) -> CoverageSnapshot {
    var snapshot = CoverageSnapshot(kinds: SyncConfig().kinds)
    for (author, range) in table {
      snapshot.record(
        CoverageInterval(
          relay: Fix.relayA, shape: Filter(authors: [Fix.authors[author].publicKey], kinds: SyncConfig().kinds).shape,
          since: range.lowerBound, until: range.upperBound))
    }
    return snapshot
  }

  static func resumePages(_ driver: SyncDriver) -> [Set<PublicKey>: Int64] {
    var pages: [Set<PublicKey>: Int64] = [:]
    for (_, spec) in driver.submitted(.fetch) {
      guard let filter = spec.filters.first else { continue }
      pages[Set(filter.authors ?? [])] = filter.since
    }
    return pages
  }

  @Test func aNewAuthorDoesNotMakeTheRelayFetchTheOthersAgain() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    let covered = Self.coverage([0: (Fix.now - 900)...(Fix.now - 300)])
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayA]], coverage: covered)))
    let (first, second) = (Fix.authors[0].publicKey, Fix.authors[1].publicKey)
    #expect(Self.resumePages(driver) == [[first]: Fix.now - 299, [second]: Fix.now - 3600])
  }

  @Test func resumeGroupsMergeToTheOldestBoundAboveTheCap() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    // Six authors with six upper ends and one without coverage: at most four groups.
    var table: [Int: ClosedRange<Int64>] = [:]
    for author in 0..<5 { table[author] = (Fix.now - 2000)...(Fix.now - 100 * Int64(author + 1)) }
    var routes: [Int: [RelayURL]] = [:]
    for author in 0..<6 { routes[author] = [Fix.relayA] }
    driver.send(.start(Fix.setup(routes, coverage: Self.coverage(table))))
    let pages = Self.resumePages(driver)
    #expect(driver.machine.config.resumeGroups == 4)
    #expect(pages.count == 4)
    let keys = Fix.authors.map(\.publicKey)
    #expect(pages[[keys[0]]] == Fix.now - 99)
    #expect(pages[[keys[1]]] == Fix.now - 199)
    #expect(pages[[keys[2]]] == Fix.now - 299)
    // The oldest groups merge, down to the oldest bound among them (the author without coverage).
    #expect(pages[[keys[3], keys[4], keys[5]]] == Fix.now - 3600)
    #expect(Set(pages.keys.flatMap { $0 }) == Set(keys))
  }

  // MARK: - F2

  static func index(_ driver: SyncDriver, where matches: (SyncCommand) -> Bool) -> Int? {
    driver.commands.firstIndex(where: matches)
  }

  static func isStream(_ command: SyncCommand) -> Bool {
    if case .submit(_, let spec) = command { spec.mode == .stream } else { false }
  }

  @Test(arguments: [
    RelayInformation(maxSubscriptions: 1), RelayInformation(maxSubscriptions: 3, maxMessageLength: 180),
  ])
  func pagesGoFirstWhenTheLiveStreamWouldTakeEverySlot(information: RelayInformation) throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    for author in 0..<4 { driver.relayEvents[Fix.relayA, default: []] += Fix.notes(author, count: 2) }
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: information)))
    var table: [Int: [RelayURL]] = [:]
    for author in 0..<4 { table[author] = [Fix.relayA] }
    driver.send(.start(Fix.setup(table)))
    #expect(!driver.submitted(.fetch).isEmpty)
    #expect(driver.submitted(.stream).isEmpty, "the live stream waits for the range")
    while let id = driver.pending.keys.first { driver.answer(id) }
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.submitted(.stream).count == 1, "the live stream goes out when the range ends")
    #expect(driver.machine.relays[Fix.relayA]?.live != nil)
    // A gap fill later takes the slots back from the stream while it pages, and returns them.
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    driver.send(.fillGap(GapFillRequest((Fix.now - 7200)...(Fix.now - 3601))))
    #expect(driver.cancelled.contains(live))
    while let id = driver.pending.keys.first { driver.answer(id) }
    #expect(driver.submitted(.stream).count == 2)
  }

  @Test func aStreamThatLeavesASlotGoesOutWithTheResume() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    #expect(driver.submitted(.stream).count == 1)
    #expect(driver.submitted(.fetch).count == 1)
  }

  @Test func aRangeOutOfTimeRecordsWhatItFetchedAndFreesItsResumeSlot() throws {
    var config = Fix.config
    config.budget.resume = 1
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 12, step: 20)
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]])))
    let range = try #require(driver.machine.ranges.values.first)
    #expect(driver.commands.contains(.scheduleTimer(.range(range.id), at: driver.now + .seconds(30))))
    let first = try #require(driver.pending.keys.first)
    driver.answer(first)
    #expect(driver.pending.count == 1, "the second page is out")
    driver.send(.timer(.range(range.id)))
    let oldest = Fix.now - 10 - 4 * 20
    #expect(driver.reports.contains(.rangeStopped(range.relay, range.since...range.until, .timeLimit)))
    #expect(driver.recorded.map { $0.since...$0.until } == [(oldest + 1)...Fix.now])
    #expect(driver.reports.contains(.resumed(range.relay, .gap(range.since...oldest))))
    #expect(driver.machine.ranges.count == 1 && driver.machine.ranges.values.first?.relay != range.relay)
    #expect(driver.submitted(.fetch).contains { $0.0 != range.relay }, "the next relay resumes")
  }
}
