import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// Review r2 of the sync machine: partial coverage under an `auth` hint (R2), the saturated-second cut (R4), a
/// saturated-second stall (R5) and reconnecting after a drop (R1). Each test failed before its fix.
struct SyncMachineReview2Tests {
  typealias Fix = SyncFixtures

  static let previous = (Fix.now - 2000)...(Fix.now - 1000)
  static let authHint: [ChunkEnd] = [.eose(hints: [.auth])]

  /// A resume over forty notes since the previous coverage, nothing answered yet.
  static func pendingResume(_ config: SyncConfig = Fix.config) -> SyncDriver {
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 40, step: 20)
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: SyncMachineTests.coverage(Fix.relayA, [0], previous))))
    return driver
  }

  static func gapReports(_ driver: SyncDriver) -> [ClosedRange<Int64>] {
    driver.reports.compactMap { if case .resumed(_, .gap(let range)) = $0 { range } else { nil } }
  }

  // MARK: - R2

  @Test func pagesHintingAuthRecordNothingWhenTheRangeRunsOutOfPages() {
    var driver = Self.pendingResume()
    while let id = driver.pending.keys.first { driver.answer(id, ends: Self.authHint) }
    #expect(driver.reports.contains { if case .rangeStopped(_, _, .stalled(.pageBudget)) = $0 { true } else { false } })
    #expect(driver.recorded.isEmpty, "what an unauthenticated reader got may be filtered: \(driver.recorded)")
    #expect(Self.gapReports(driver) == [(Self.previous.upperBound + 1)...Fix.now])
  }

  @Test func pagesHintingAuthRecordNothingWhenTheRangeRunsOutOfTime() throws {
    var driver = Self.pendingResume()
    let range = try #require(driver.machine.ranges.values.first)
    let first = try #require(driver.pending.keys.first)
    driver.answer(first, ends: Self.authHint)
    driver.send(.timer(.range(range.id)))
    #expect(driver.reports.contains(.rangeStopped(Fix.relayA, range.since...range.until, .timeLimit)))
    #expect(driver.recorded.isEmpty, "\(driver.recorded)")
    #expect(Self.gapReports(driver) == [range.since...range.until])
  }

  // MARK: - R4

  /// Answers the one pending page by hand with these events and EOSE (a relay that cuts its pages).
  static func reply(_ driver: inout SyncDriver, _ events: [Event]) throws {
    #expect(driver.pending.count == 1)
    let id = try #require(driver.pending.keys.first)
    let pending = driver.pending.removeValue(forKey: id)
    let relay = try #require(pending).relay
    driver.send(.events(relay, id, events, unstored: []))
    driver.send(.finished(relay, id, RequestOutcome(ends: [.eose(hints: nil)])))
  }

  @Test func aPartialRangeStopsAboveASecondTheRelayWasShownToCut() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let notes = Fix.notes(0, count: 5, step: 10)  // now - 10 ... now - 50
    // Three of five asked for; then the boundary second alone; then older events under it: that second was cut.
    try Self.reply(&driver, Array(notes[0...2]))
    try Self.reply(&driver, [notes[2]])
    try Self.reply(&driver, Array(notes[3...4]))
    #expect(driver.reports.contains { if case .rangeStopped(_, _, .stalled(.pageBudget)) = $0 { true } else { false } })
    // The oldest fetched is now - 50, but now - 30 may hold events the relay did not send: the top starts above it.
    #expect(driver.recorded.map { $0.since...$0.until } == [(notes[2].createdAt + 1)...Fix.now])
  }

  // MARK: - R5

  @Test func gapFillsShrinkDownToASecondTooBusyToPage() {
    var driver = SyncDriver()
    let author = Fix.authors[0]
    let busy = Fix.now - 1000
    driver.relayEvents[Fix.relayA] =
      (0..<4).map { author.sign(createdAt: Fix.now - 600 - Int64($0) * 100, kind: 1, content: "above \($0)") }
      + (0..<7).map { author.sign(createdAt: busy, kind: 1, content: "busy second \($0)") }
      + (0..<3).map { author.sign(createdAt: Fix.now - 1500 - Int64($0) * 100, kind: 1, content: "below \($0)") }
    // Covered except for (now - 2000)...(now - 500).
    var coverage = SyncMachineTests.coverage(Fix.relayA, [0], (Fix.now - 3600)...(Fix.now - 2001))
    coverage.record(
      CoverageInterval(
        relay: Fix.relayA, shape: Filter(authors: [author.publicKey], kinds: SyncConfig().kinds).shape,
        since: Fix.now - 499,
        until: Fix.now))
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: coverage)))
    let window = (Fix.now - 3600)...Fix.now
    #expect(driver.machine.gaps(in: window).rows == [(Fix.now - 2000)...(Fix.now - 500)])
    // The reviewer's probe: three fills. The first records down to just above the busy second; the busy second, a full
    // page of one second, stays in the gap.
    var rows: [[ClosedRange<Int64>]] = []
    for _ in 0..<3 {
      driver.send(.fillGap(GapFillRequest(window)))
      rows.append(driver.machine.gaps(in: window).rows)
    }
    #expect(
      driver.reports.contains {
        if case .rangeStopped(_, _, .stalled(.saturatedSecond(busy))) = $0 { true } else { false }
      })
    #expect(rows == Array(repeating: [(Fix.now - 2000)...busy], count: 3), "\(rows)")
    #expect(driver.recorded.allSatisfy { !($0.since...$0.until).contains(busy) })
  }
}
