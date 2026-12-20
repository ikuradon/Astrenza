import DebugTimelineWorld
import Foundation
import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

// MARK: - A gap load across a restart

extension HomeDeferredRebuildTests {
  /// Settings saved while a gap row loads restart the sync: the restarted list does not take the stopped sync's load
  /// over (unlike a rebuild of the same sync), so its own tap loads the gap from the restarted sync. The restarted
  /// sync's feed reads as many refresh marks as the stopped sync's fill will mark; then that fill ends, and once its
  /// load's task ended, its result has neither ended the restarted list's load nor replaced the restarted sync's gaps
  /// with the stopped one's.
  @Test func aGapLoadOfAStoppedSyncNeverReachesTheRestartedList() async throws {
    let started = try await world.home(onScreen: false, gaps: [gap])
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    let session = driver.tabs.session
    try #require(shown.index(of: gapRow) != nil, "no gap row shows")
    await sync.setHoldFills(true)
    shown.loadGap(gapRow)
    await eventually { await sync.heldFillCount == 1 }

    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    let restartedSync = try #require(backend.lastSync)
    try #require(restartedSync !== sync, "the settings did not restart the sync")
    await restartedSync.setAuthors([world.alice.publicKey, world.bob.publicKey])
    let other: ClosedRange<Int64> = 3_050...3_450
    await restartedSync.publish { $0.gaps = [gap, other] }
    await restartedSync.finishDiscovery()
    await eventually { session.homeStarts == 2 }
    await eventually { model.source.map { $0 !== shown } ?? false }
    let restarted = try #require(model.source)
    await eventually { restarted.reportedGaps == [gap, other] }
    #expect(restarted.loadingGaps[gap.lowerBound] == nil, "the restarted list took over the stopped sync's load")

    restarted.tick(now: 2)
    try #require(restarted.index(of: gapRow) != nil, "no gap row shows on the restarted list")
    await restartedSync.setHoldFills(true)
    restarted.loadGap(gapRow)
    #expect(restarted.loadingGaps[gap.lowerBound] == gap, "the restarted list's tap loads nothing")

    // The stopped sync's fill marks the end of what it stored with its next mark. The restarted feed reads as many
    // marks first, so a load that waited on the restarted feed's marks would not wait at all.
    let staleMark = await sync.marks + 1
    await eventually { await restartedSync.storedSubscriberCount >= 1 }
    while await restartedSync.marks < staleMark { await restartedSync.store([]) }
    await eventually { (model.shownMarksRead ?? 0) >= staleMark }
    try #require(model.gapLoadsEnded == 0, "a load ended before the stopped sync's fill")
    await sync.finishFills()
    await eventually { model.gapLoadsEnded == 1 }
    restarted.tick(now: 3)
    #expect(restarted.loadingGaps[gap.lowerBound] == gap, "the stopped sync's fill ended the restarted list's load")
    #expect(restarted.reportedGaps == [gap, other], "the stopped sync's fill replaced the restarted sync's gaps")
    await restartedSync.finishFills()
  }
}
