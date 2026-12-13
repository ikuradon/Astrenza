import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// Retention waits until no range pages, and no range starts while it waits or runs (decision 0002, "Sync, coverage
/// and gaps"). Every way a range leaves the machine opens the gate once it was the last.
struct SyncMachineRetentionGateTests {
  typealias Fix = SyncFixtures

  /// A relay's resume pages; retention is asked for and waits for it.
  static func waitingForAResume() throws -> SyncDriver {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    #expect(!driver.machine.ranges.isEmpty, "no resume pages")
    driver.send(.requestRetention)
    #expect(!driver.commands.contains(.runRetention), "retention ran while a range paged")
    return driver
  }

  /// The session of the relay whose range retention waited for is replaced: the range is held for retention instead of
  /// paging again, so retention runs now, and the range pages again once it finished.
  @Test func aReplacedSessionWhoseRangeRetentionWaitedForLetsRetentionRun() throws {
    var driver = try Self.waitingForAResume()
    let fetches = driver.submitted(.fetch).count
    let before = driver.commands.count
    driver.send(.sessionReplaced(Fix.relayA))
    #expect(driver.machine.ranges.isEmpty, "the range paged again while retention waited")
    #expect(driver.commands[before...].contains(.runRetention), "retention waits for a range that no longer pages")
    #expect(driver.submitted(.fetch).count == fetches, "a page went out while retention ran")
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(!driver.machine.ranges.isEmpty, "the held range did not page again after retention")
    #expect(driver.submitted(.fetch).count > fetches)
  }

  /// The plain case the gate was built for: the last range ends and retention runs.
  @Test func retentionRunsWhenTheLastRangeEnds() throws {
    var driver = try Self.waitingForAResume()
    while let id = driver.pending.keys.min(by: { $0.description < $1.description }) { driver.answer(id) }
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.commands.contains(.runRetention))
  }
}
