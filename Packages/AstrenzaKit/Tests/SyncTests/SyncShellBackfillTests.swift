import AstrenzaCore
import NostrKit
import RelayPool
import SyncCore
import Testing

@testable import Sync

/// What the automatic backfill learns from the app (decision 0002, "Backfill after an absence"): whether the path is
/// metered, and which gap rows are on screen. Both reach the running machine, and a machine started later.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellBackfillTests {
  typealias Fix = SyncFixtures

  @Test func thePathsCostReachesTheMachineAndOneStartedLater() async throws {
    let bed = try SyncWorld.make()
    await bed.sync.discover()
    await bed.settle()
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await bed.sync.startHome()
    await bed.settle()
    #expect(await bed.sync.machine?.meteredPath == false, "a free path before the start reaches the machine")

    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["cellular"], isExpensive: true))
    await bed.settle()
    #expect(await bed.sync.machine?.meteredPath == true)
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await bed.settle()
    #expect(await bed.sync.machine?.meteredPath == false)
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"], isConstrained: true))
    await bed.settle()
    #expect(await bed.sync.machine?.meteredPath == true, "Low Data Mode is metered")
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false))
    await bed.settle()
    #expect(await bed.sync.machine?.meteredPath == true, "a path that went away keeps the last answer")
  }

  @Test func aMachineAssumesAMeteredPathUntilAPathSaysOtherwise() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    #expect(await bed.sync.machine?.meteredPath == true)
  }

  @Test func theGapRowsOnScreenReachTheMachineAndOneStartedLater() async throws {
    let bed = try SyncWorld.make()
    await bed.sync.discover()
    await bed.settle()
    let first = [(Fix.now - 600)...(Fix.now - 300)]
    await bed.sync.setGapsOnScreen(first)
    await bed.sync.startHome()
    await bed.settle()
    #expect(await bed.sync.machine?.gapsOnScreen == first)

    await bed.sync.setGapsOnScreen([])
    await bed.settle()
    #expect(await bed.sync.machine?.gapsOnScreen == [])
  }

  /// The list reports a row on screen, off it and on it again while the sync is busy with an earlier input: the last
  /// report wins, though it equals the one the sync handled before.
  @Test func theLastGapRowsOnScreenWinWhileTheSyncIsBusy() async throws {
    let bed = try SyncWorld.make()
    await bed.sync.discover()
    await bed.settle()
    let row = [(Fix.now - 600)...(Fix.now - 300)]
    await bed.sync.setGapsOnScreen(row)
    await bed.settle()
    let gate = Gate()
    await bed.sync.holdSessionChecks { await gate.pass() }
    let starting = Task { await bed.sync.startHome() }
    guard await spin(until: { await gate.holding > 0 }) else { return }
    await bed.sync.setGapsOnScreen([])
    await bed.sync.setGapsOnScreen(row)
    await gate.release()
    await starting.value
    await bed.settle()
    #expect(await bed.sync.machine?.gapsOnScreen == row)
  }
}
