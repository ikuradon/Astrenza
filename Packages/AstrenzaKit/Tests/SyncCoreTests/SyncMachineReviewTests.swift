import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The sequences review r1 of the sync machine found (one test per finding, each failing before its fix).
struct SyncMachineReviewTests {
  typealias Fix = SyncFixtures

  // MARK: - F6

  @Test func aGapFillNeverRecordsTimeAfterNow() {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.fillGap((Fix.now - 7200)...(Fix.now + 3600)))
    #expect(!driver.recorded.isEmpty)
    #expect(driver.recorded.allSatisfy { $0.until <= Fix.now }, "\(driver.recorded)")
    let fetches = driver.submitted(.fetch).count
    driver.send(.fillGap((Fix.now + 10)...(Fix.now + 3600)))
    #expect(driver.submitted(.fetch).count == fetches, "a window wholly in the future is ignored")
  }
}
