import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The live stream counts as covered only from when it went out on an open connection (`homeGaps`). The seconds between
/// the relay's resume and that moment are paged, so a connection that opens late, a foreground whose connection
/// returns late, or a stream that waited for a one-slot relay's pages leaves no gap row (M2b-6c review r1, H2).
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
}
