import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The reconnect guards of the live stream in the status order the world loop does not use (M2b-5a review r3, L1): a
/// shell may report `.waiting` before the page that the drop interrupted ends. Each test fails under one of the
/// mutants the review listed.
struct SyncMachineReconnectGuardTests {
  typealias Fix = SyncFixtures

  static let oneSlot = RelayInformation(maxSubscriptions: 1)

  /// A resume paging on a 1-slot relay: its page holds the only slot, so the live stream waits for it.
  static func pagingOnOneSlot() throws -> (SyncDriver, RequestID) {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: oneSlot)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    #expect(driver.submitted(.stream).isEmpty, "the page goes first on a 1-slot relay")
    let page = try #require(driver.pending.keys.first)
    return (driver, page)
  }

  static func interrupted(_ driver: inout SyncDriver, _ page: RequestID) {
    driver.pending[page] = nil
    driver.send(.finished(Fix.relayA, page, RequestOutcome(ends: [.interrupted])))
  }

  /// (a) `.waiting` first, then the page ends interrupted: the stream that waited for the page goes out, so the lazy
  /// session has a reason to reconnect.
  @Test func aStreamGoesOutWhenThePageEndsAfterTheRelayReportedWaiting() throws {
    var (driver, page) = try Self.pagingOnOneSlot()
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.waiting, information: Self.oneSlot)))
    #expect(driver.submitted(.stream).isEmpty, "the page still holds the only slot")
    Self.interrupted(&driver, page)
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.submitted(.stream).count == 1, "the queued stream keeps the demand while the relay waits")
    #expect(driver.machine.relays[Fix.relayA]?.live != nil)
  }

  /// (b) The same sequence with the relay closed for good: nothing is queued there.
  @Test func noStreamGoesOutWhenThePageEndsOnARelayClosedForGood() throws {
    var (driver, page) = try Self.pagingOnOneSlot()
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.closedForGood, information: Self.oneSlot)))
    Self.interrupted(&driver, page)
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.submitted(.stream).isEmpty)
    #expect(driver.machine.relays[Fix.relayA]?.live == nil)
  }

  /// (b) `.waiting` after the app went to the background or the path went down: nothing is queued.
  @Test(arguments: [SyncInput.background, .networkPath(available: false)])
  func noStreamGoesOutForAWaitingRelayWhilePaused(_ pause: SyncInput) throws {
    var (driver, _) = try Self.pagingOnOneSlot()
    driver.send(pause)
    #expect(driver.machine.ranges.isEmpty, "the pause stopped the range")
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.waiting, information: Self.oneSlot)))
    #expect(driver.submitted(.stream).isEmpty)
    #expect(driver.machine.relays[Fix.relayA]?.live == nil)
  }

  /// Only `.waiting` queues a stream: a relay that goes offline (its session heard the path go before the machine did)
  /// or is connecting gets none.
  @Test(arguments: [RelayStatus.Link.offline, .connecting, .background, .idle])
  func noStreamGoesOutForALinkOtherThanWaiting(_ link: RelayStatus.Link) {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.machine.relays[Fix.relayA]?.live != nil)
    let streams = driver.submitted(.stream).count
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(link)))
    #expect(driver.machine.relays[Fix.relayA]?.live == nil, "the stream went with the connection")
    #expect(driver.submitted(.stream).count == streams)
  }
}
