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

extension HomeRestoreTests {
  /// A list built while Home was hidden has not placed its fallback yet, so it reported no reading position: a rebuild
  /// of it places the post and offset it will place (its pending restore), with the marker as it is, never the saved
  /// position the fallback stands in for. The `heldRebuildIgnoresPending` mutant restores the saved position instead.
  @Test(arguments: [nil, HomeTimelineMutant.heldRebuildIgnoresPending])
  func aRebuildBeforeTheFallbackWasPlacedPlacesWhatTheListWillPlace(mutant: HomeTimelineMutant?) throws {
    let relaunch = FallbackRelaunch(.deleted, mutant: mutant)
    let hidden = relaunch.source
    let pending = try #require(hidden.pendingRestore)
    try #require(pending == TimelineAnchor(rowID: relaunch.fallback, offset: 0) && hidden.readingAnchor == nil)
    let restore = hidden.heldRebuildRestore
    guard mutant == nil else {
      #expect(restore == nil, "the mutant placed the pending restore: the check proves nothing")
      return
    }
    let placed = try #require(restore, "the rebuild restores the saved position the fallback stands in for")
    #expect(HomeTimelineSource.rowID(placed.saved.post) == relaunch.fallback)
    #expect(placed.saved.offset == 0)
    #expect(placed.saved.marker == relaunch.restore.marker)
    #expect(placed.order == hidden.post(relaunch.fallback)?.order)
  }

  /// A restart whose first page could not be read fills a new list with nothing restored: it still takes the saved
  /// position the fallback of the shown list stands in for, and its read marker, so a newer post it then shows and
  /// reports is neither saved nor read, and it counts as unread. The `heldMarkerDropped` mutant takes the saved
  /// position only: the new post is read.
  @Test(arguments: [nil, HomeTimelineMutant.heldMarkerDropped])
  func aRestartThatReadNoPageKeepsTheHoldAndTheMarker(mutant: HomeTimelineMutant?) throws {
    let relaunch = FallbackRelaunch(.deleted)
    relaunch.place()
    let shown = relaunch.source
    let restarted = HomeTimelineSource(authors: [FallbackRelaunch.alice, FallbackRelaunch.bob], mutant: mutant)
    restarted.start([], cut: false)
    restarted.takeHeldPosition(from: shown)
    restarted.tick(now: 1)
    let newer = HomeFixtures.event(FallbackRelaunch.alice, 2_000)
    restarted.receive([newer])
    restarted.tick(now: 2)
    let row = HomeTimelineSource.rowID(newer.id)
    try #require(restarted.index(of: row) != nil, "the newer post does not show")
    restarted.readingAnchor = TimelineAnchor(rowID: row, offset: 0)
    #expect(restarted.savedPosition == relaunch.saved, "the restarted list saved the newer post")
    guard mutant == nil else {
      #expect(
        restarted.unread.marker != relaunch.restore.marker, "the mutant kept the marker: the check proves nothing")
      return
    }
    #expect(restarted.unread.marker == relaunch.restore.marker, "the restarted list moved the read marker")
    #expect(restarted.unreadCount == 1, "the newer post was read")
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
