import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// Two gap fills at once: each range and stop carries its fill, so a fill waits for and reports
/// only its own ranges.
struct SyncMachineFillTagTests {
  typealias Fix = SyncFixtures

  @Test func aFillReportsOnlyItsOwnStopsWhileAnotherStalls() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 30)
    driver.relayEvents[Fix.relayB] = Fix.notes(1, count: 30, newest: Fix.now - 1_500)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]])))
    let report = driver.machine.gaps(in: driver.machine.windowStart...driver.unix)
    let onA = try #require(report.missing[Fix.authors[0].publicKey]?.last)
    let onB = try #require(report.missing[Fix.authors[1].publicKey]?.last)
    #expect(onB.upperBound < onA.upperBound)
    driver.autoAnswer = false
    // Fill 1 pages only relay A (author 1 is covered there); fill 2 pages both relays.
    driver.send(.fillGap(GapFillRequest((onB.upperBound + 1)...onA.upperBound)))
    driver.send(.fillGap(GapFillRequest(onA.lowerBound...onB.upperBound)))
    let first = driver.machine.fills - 1
    let second = driver.machine.fills
    let onBRange = try #require(driver.machine.ranges.values.first { $0.relay == Fix.relayB })
    #expect(onBRange.fills == [second])
    // Fill 2's range on relay B runs out of time first; fill 1 is still paging.
    driver.send(.timer(.range(onBRange.id)))
    #expect(driver.machine.isFilling(first))
    #expect(driver.machine.gapStops.stops(of: second) == [.timeLimit])
    SyncMachineLiveGapTests.answerAll(&driver)
    #expect(!driver.machine.isFilling(first))
    #expect(!driver.machine.isFilling(second))
    #expect(driver.machine.gapStops.stops(of: first).isEmpty, "fill 2's stop is not fill 1's")
    #expect(driver.machine.gapStops.stops(of: second) == [.timeLimit])
  }

  /// The same range asked for twice while retention runs pages once, and both fills wait for it.
  @Test func aRangeTwoFillsAskForWhileHeldPagesOnceForBoth() {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 30)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let gap = driver.machine.windowStart...(driver.unix - 1_000)
    driver.send(.requestRetention)
    driver.send(.fillGap(GapFillRequest(gap)))
    driver.send(.fillGap(GapFillRequest(gap)))
    let (first, second) = (driver.machine.fills - 1, driver.machine.fills)
    #expect(driver.machine.held.count == 1)
    #expect(driver.machine.isFilling(first) && driver.machine.isFilling(second))
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(!driver.machine.isFilling(first) && !driver.machine.isFilling(second))
    #expect(driver.machine.gapStops.stops(of: first).isEmpty && driver.machine.gapStops.stops(of: second).isEmpty)
  }
}
