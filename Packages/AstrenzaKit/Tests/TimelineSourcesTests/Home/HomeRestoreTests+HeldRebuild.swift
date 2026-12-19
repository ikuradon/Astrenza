import Foundation
import Testing
import TimelineRows

@testable import TimelineSources

/// A rebuild while a fallback restore holds, where the post it places would show none of itself at its offset in the
/// layout (decision 0002, "Reading position and unread badge").
extension HomeRestoreTests {
  /// A rebuild while the fallback holds and the list keeps the gap row that closes the window in place, with the post
  /// above it ending above the ruler: the rebuild places that post at the ruler, where it shows, not at its offset in
  /// the layout, where none of it shows; the rebuilt list still keeps the saved position the fallback stands in for.
  /// The `substituteOffScreen` mutant places it at that offset.
  @Test(arguments: [nil, HomeTimelineMutant.substituteOffScreen])
  func aRebuildPlacesThePostAboveAClosingGapRowAtTheRulerWhereItWouldShowNone(mutant: HomeTimelineMutant?) throws {
    let relaunch = FallbackRelaunch(.pastTheRead, mutant: mutant)
    relaunch.place()
    let shown = relaunch.source
    let gapRow = try #require(shown.rows.last?.id)
    try #require(shown.savablePost(gapRow) == nil, "the window is not closed by a gap row")
    let placement = FixedPlacement(rows: [
      relaunch.fallback: (offset: -130, height: 100), gapRow: (offset: -30, height: 88),
    ])
    shown.rowPlacement = placement
    shown.restoredReferenceEnded(.offsetChanged)
    shown.readingAnchor = TimelineAnchor(rowID: gapRow, offset: -30)
    #expect(shown.savedPosition == relaunch.saved, "the list saved what it shows while the fallback holds")
    var restore = try #require(shown.heldRebuildRestore)
    #expect(HomeTimelineSource.rowID(restore.saved.post) == relaunch.fallback)
    guard mutant == nil else {
      #expect(restore.saved.offset == -130, "\(restore.saved.offset)")
      return
    }
    #expect(restore.saved.offset == 0, "placed at \(restore.saved.offset), where the post shows none of itself")
    restore.keepsOffset = true
    let rebuilt = HomeTimelineSource(authors: [FallbackRelaunch.alice, FallbackRelaunch.bob])
    rebuilt.start(Array(FallbackRelaunch.posts[5...].reversed()), cut: true)
    rebuilt.restore(restore)
    rebuilt.takeHeldPosition(from: shown)
    rebuilt.tick(now: 1)
    #expect(rebuilt.pendingRestore == TimelineAnchor(rowID: relaunch.fallback, offset: 0))
    let anchor = try #require(rebuilt.pendingRestore)
    rebuilt.didRestore()
    rebuilt.readingAnchor = anchor
    #expect(rebuilt.savedPosition == relaunch.saved, "the rebuilt list saved the fallback")
  }
}

/// A list that lays out the rows it is given at fixed offsets from the ruler, on a 600 pt screen.
@MainActor
final class FixedPlacement: TimelineRowPlacement {
  let rows: [TimelineRowID: (offset: CGFloat, height: CGFloat)]

  init(rows: [TimelineRowID: (offset: CGFloat, height: CGFloat)]) { self.rows = rows }

  func rulerOffset(of id: TimelineRowID) -> CGFloat? { rows[id]?.offset }

  func shows(_ id: TimelineRowID, atRulerOffset offset: CGFloat) -> Bool {
    guard let height = rows[id]?.height else { return false }
    return min(offset + height, 600) - max(offset, 0) > 1
  }
}
