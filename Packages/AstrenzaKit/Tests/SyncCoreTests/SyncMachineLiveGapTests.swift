import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The live stream counts as covered only from when it went out on an open connection (`homeGaps`). The seconds between
/// the relay's resume and that moment are paged, so a connection that opens late, a foreground whose connection
/// returns late, or a stream that waited for a one-slot relay's pages leaves no gap row. Those seconds are paged only
/// after the resume reached its upper end, so they never record coverage above a resume that did not.
struct SyncMachineLiveGapTests {
  typealias Fix = SyncFixtures

  static let oneSlot = RelayInformation(maxSubscriptions: 1)

  /// Answers every pending fetch, also those the answers start, at the driver's current second.
  static func answerAll(_ driver: inout SyncDriver) {
    while let id = driver.pending.keys.min(by: { $0.description < $1.description }) {
      driver.answer(id)
    }
  }

  static func rows(_ driver: SyncDriver) -> [ClosedRange<Int64>] {
    driver.machine.homeGaps(unixNow: driver.unix + 1).rows
  }

  /// The resume starts while the connection is still coming up and pages `until` the start; the connection opens
  /// `delay` seconds later, and the resume's pages are answered after that.
  @Test(arguments: [0, 1, 2, 5, 20] as [Int64])
  func aConnectionThatOpensLateLeavesNoGap(delay: Int64) {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.connecting)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.unix += delay
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    Self.answerAll(&driver)
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.machine.relays[Fix.relayA]?.live != nil)
    #expect(Self.rows(driver).isEmpty, "the seconds before the connection opened were paged")
  }

  /// Ten minutes in the background, then the foreground: the resume starts at once, the connection returns 5 s later.
  @Test func aForegroundWhoseConnectionReturnsLateLeavesNoGap() {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    #expect(Self.rows(driver).isEmpty)
    driver.autoAnswer = false
    driver.unix += 600
    driver.send(.background)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.background)))
    driver.send(.foreground)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.connecting)))
    driver.unix += 5
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    Self.answerAll(&driver)
    #expect(driver.machine.relays[Fix.relayA]?.live != nil)
    #expect(Self.rows(driver).isEmpty, "the seconds before the connection returned were paged")
  }

  /// A one-slot relay: the stream waits for the resume's pages, which take 10 s, and is sent after them.
  @Test func aStreamThatWaitedForTheResumeOnOneSlotLeavesNoGap() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: Self.oneSlot)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    #expect(driver.submitted(.stream).isEmpty, "the page goes first on a one-slot relay")
    driver.unix += 10
    Self.answerAll(&driver)
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.machine.relays[Fix.relayA]?.live != nil, "the stream went out after the pages")
    #expect(Self.rows(driver).isEmpty, "the seconds the stream waited were paged")
  }

  /// A one-slot relay whose every answer takes 10 s: each page up to the stream makes the stream wait again, so the
  /// sync stops after `liveFollowUps` of them and keeps the stream; what it did not page stays a gap.
  @Test func aSlowOneSlotRelayGetsAtMostTheFollowUpPagesAndKeepsItsStream() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: Self.oneSlot)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    var rounds = 0
    while !driver.pending.isEmpty, rounds < 20 {
      // Only the fetches out now are answered, 10 s later; those the answers start wait for the next round.
      driver.unix += 10
      for id in driver.pending.keys.sorted(by: { $0.description < $1.description }) { driver.answer(id) }
      rounds += 1
    }
    #expect(driver.pending.isEmpty, "the follow-up pages stopped")
    let relay = driver.machine.relays[Fix.relayA]
    #expect(relay?.followUps == driver.machine.config.liveFollowUps)
    #expect(relay?.live != nil, "the stream stays")
    let paged = relay?.pagedUntil ?? 0
    let sent = relay?.liveSent ?? 0
    #expect(paged + 1 < sent)
    #expect(Self.rows(driver) == [(paged + 1)...(sent - 1)], "only what the last stream waited for is a gap")
  }

  static func resumeStart(_ driver: SyncDriver, on relay: RelayURL = Fix.relayA) -> Int64? {
    driver.machine.ranges.values.filter { $0.relay == relay && $0.purpose == .resume }.map(\.since).min()
  }

  static func coveredUpper(_ driver: SyncDriver, on relay: RelayURL = Fix.relayA) -> Int64? {
    driver.machine.coverage.covered(Fix.authors[0].publicKey, on: relay).last?.upperBound
  }

  /// Ten minutes in the background, the foreground's connection returns 5 s late, and the app leaves again before the
  /// resume's page answered: what was paged above the resume must not move the next resume's start.
  @Test func aResumeLeftBeforeItsPageAnsweredStartsAgainAtTheOldCoverage() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let covered = try #require(Self.coveredUpper(driver))
    driver.autoAnswer = false
    driver.unix += 600
    driver.send(.background)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.background)))
    driver.send(.foreground)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.connecting)))
    driver.unix += 5
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    #expect(Self.resumeStart(driver) == covered + 1)
    // Every page above the resume's is answered, also those the answers start; the resume's own are not.
    while let id = driver.pending.filter({ ($0.value.spec.filters.first?.since ?? 0) > covered + 1 }).keys.min(by: {
      $0.description < $1.description
    }) {
      driver.answer(id)
    }
    driver.unix += 5
    driver.send(.background)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.background)))
    driver.unix += 60
    driver.send(.foreground)
    #expect(Self.coveredUpper(driver) == covered, "nothing above the old coverage was recorded")
    #expect(Self.resumeStart(driver) == covered + 1, "the next resume starts at the old coverage")
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    Self.answerAll(&driver)
    #expect(Self.rows(driver).isEmpty)
  }

  /// A one-slot relay whose first resume runs out of time with nothing answered: the stream goes out, and the next
  /// resume still starts at the window's start.
  @Test func aOneSlotResumeOutOfTimeWithNothingStartsAgainAtTheWindow() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: Self.oneSlot)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let windowStart = driver.machine.windowStart
    let range = try #require(driver.machine.ranges.values.first)
    #expect(range.since == windowStart)
    driver.unix += 30
    driver.send(.timer(.range(range.id)))
    #expect(driver.machine.relays[Fix.relayA]?.live != nil, "the stream went out after the resume")
    Self.answerAll(&driver)
    #expect(Self.coveredUpper(driver) == nil, "nothing was recorded")
    driver.send(.background)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.background)))
    driver.unix += 60
    driver.send(.foreground)
    #expect(Self.resumeStart(driver) == windowStart, "the next resume starts at the window's start")
  }

  /// Two relays and a resume budget of one: the relay whose resume waits in the queue pages nothing up to its stream
  /// until its resume starts, which pages from its coverage.
  @Test func aRelayWhoseResumeIsQueuedPagesNothingBeforeIt() throws {
    var config = Fix.config
    config.budget.resume = 1
    var driver = SyncDriver(config: config)
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.relayEvents[Fix.relayB] = Fix.notes(1, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]])))
    #expect(driver.machine.ranges.isEmpty)
    driver.autoAnswer = false
    driver.unix += 600
    driver.send(.background)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.background)))
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.background)))
    driver.send(.foreground)
    let queued = try #require(driver.machine.resumeQueue.first)
    let resuming = queued == Fix.relayA ? Fix.relayB : Fix.relayA
    #expect(Self.resumeStart(driver, on: resuming) != nil)
    driver.unix += 5
    driver.send(.relayStatus(queued, SyncDriver.status(.open)))
    #expect(driver.machine.relays[queued]?.live != nil, "the queued relay's stream went out")
    #expect(!driver.machine.ranges.values.contains { $0.relay == queued }, "nothing pages there before its resume")
    Self.answerAll(&driver)
    #expect(driver.machine.resumeQueue.isEmpty)
    Self.answerAll(&driver)
    #expect(driver.machine.ranges.isEmpty)
  }

  /// The foreground's connection returns 5 s late and the resume's page ends cut off (the connection went away, or the
  /// relay went silent): what the resume did not record is not paged above it, so the next resume starts at the old
  /// coverage.
  @Test(arguments: [.interrupted, .timedOut] as [ChunkEnd])
  func aResumeCutOffByTheConnectionStartsAgainAtTheOldCoverage(end: ChunkEnd) throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let covered = try #require(Self.coveredUpper(driver))
    driver.autoAnswer = false
    driver.unix += 600
    driver.send(.background)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.background)))
    driver.send(.foreground)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.connecting)))
    driver.unix += 5
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let page = try #require(driver.pending.keys.min(by: { $0.description < $1.description }))
    driver.answer(page, ends: [end])
    #expect(!driver.machine.ranges.values.contains { $0.purpose == .resume && $0.since == covered + 1 })
    Self.answerAll(&driver)
    #expect(Self.coveredUpper(driver) == covered, "nothing above the old coverage was recorded")
    driver.send(.background)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.background)))
    driver.unix += 60
    driver.send(.foreground)
    #expect(Self.resumeStart(driver) == covered + 1, "the next resume starts at the old coverage")
  }

  /// The connection opens 5 s late while retention waits for the resume's page: the seconds up to the stream cannot be
  /// paged when the resume ends (retention runs), so they are paged when retention finishes.
  @Test func theSecondsUpToALateStreamArePagedAfterRetention() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.connecting)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.unix += 5
    driver.send(.requestRetention)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    Self.answerAll(&driver)
    #expect(driver.commands.contains(.runRetention))
    #expect(driver.machine.ranges.isEmpty)
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    Self.answerAll(&driver)
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.machine.relays[Fix.relayA]?.live != nil)
    #expect(Self.rows(driver).isEmpty, "the seconds before the connection opened were paged")
  }
}
