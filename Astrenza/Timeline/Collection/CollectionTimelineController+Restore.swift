import Observation
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Restore and the reading position (the anchor bookkeeping is in `CollectionTimelineController+Anchor`).
extension CollectionTimelineController {
  /// Re-arms itself on every change of `source.pendingRestore`.
  func observeRestoreRequests() {
    withObservationTracking {
      _ = source.pendingRestore
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.observeRestoreRequests()
        self?.applyPendingRestore()
      }
    }
  }

  /// Places the requested row at the requested offset (measured first, so it lands exactly), measures
  /// the rows around it, and reports the restore done. Runs before the collection view lays out. An offset past the end
  /// of the content (a position saved while end space was in use, the rows below it gone since) gets the end space it
  /// needs first, as a change does (`reserveEndSpace`); UIKit would clamp it into the content at its next layout change.
  /// A placement that would show no post is corrected before the first frame shows it, as a change is: a relaunch
  /// restore whose post would show none of itself at the saved offset, as UIKit places it on the pixel grid (a position
  /// saved off screen, or less than a pixel on screen with another bar inset), puts it at the ruler,
  /// and a restore that would leave every post above the ruler puts the last post there (`referenceShowingAPost`). The
  /// list holds and reports the placement it lands. The `restoreOffScreen` mutant places the saved offset as it is.
  func applyPendingRestore() {
    guard let anchor = source.pendingRestore, let collectionView, let heightCache,
      collectionView.bounds.height > 0, let index = indexByID[anchor.rowID], let row = source.row(anchor.rowID)
    else { return }
    let height = heightCache.measure(row)
    layout.updateHeights([index: height])
    layout.commitHeightChanges(offsetAdjustment: 0)
    let holds = source.pendingRestoreHolds
    endTapToken(holds ? .restore : .jump)
    var placed = Reference(id: anchor.rowID, offset: anchor.offset)
    if holds, mutant != .restoreOffScreen, !shows(row: index, atRulerOffset: anchor.offset) { placed.offset = 0 }
    // A relaunch restore: from here on the restored row is the compensation reference (measuring around it
    // included). A jump (setup, or a future "jump to post") holds nothing: rule R6 picks the reference.
    restoredReference = holds ? placed : nil
    let mayLackRows = source.pendingRestoreMayLackRows
    let place = {
      placed = self.referenceShowingAPost(placed)
      guard let index = self.indexByID[placed.id] else { return }
      // No empty room above the first row.
      if mayLackRows { placed.offset = min(placed.offset, self.layout.top(of: index)) }
      self.reserveEndSpace(EndReservation(reference: placed, overscroll: 0), report: true)
      self.setOffsetY(self.layout.top(of: index) - placed.offset - self.barInsets.top)
    }
    place()
    ensureMeasured()
    place()
    if holds { restoredReference = placed }
    // A restored place never follows, also at the top (a relaunch); the pill's jump is the user's move there.
    endFollowing()
    movedByUser = jumpsToNewest && !holds
    jumpsToNewest = false
    if placed != Reference(id: anchor.rowID, offset: anchor.offset) {
      log("restoreShowsAPost", delta: placed.offset - anchor.offset, rows: [placed.id])
    }
    source.didRestore()
    source.readingAnchor = TimelineAnchor(rowID: placed.id, offset: placed.offset)
  }

  /// Row `index`, kept with its top `offset` from the ruler, shows more than the picker's tolerance of itself in the
  /// visible area, where UIKit places it on the pixel grid (`placedOffset(ofRow:at:)`). The `showsUnaligned` and
  /// `placementUnaligned` mutants judge the requested offset.
  func shows(row index: Int, atRulerOffset offset: CGFloat) -> Bool {
    guard let collectionView, index < layout.count else { return false }
    let visible = collectionView.bounds.height - barInsets.top - barInsets.bottom
    let unaligned = mutant == .showsUnaligned || mutant == .placementUnaligned
    let placed = unaligned ? offset : placedOffset(ofRow: index, at: offset)
    return min(placed + layout.heights[index], visible) - max(placed, 0) > CGFloat(ProbeViewport.visibilityTolerance)
  }

  /// Reports the compensation reference as the reading position: the restored row at its saved offset while
  /// it holds (so a relaunch before the user acts restores the same saved position, TL-1 b), else the top
  /// anchor. Nothing while a relaunch restore is still pending. While a batch applies a fill whose posts landed above the
  /// row the list kept, the report names that row (`keptBelowFill`): the posts moved, the reader did not scroll.
  func reportReadingAnchor() {
    // While a relaunch restore waits for its row, the list shows a position nobody read (its top, before the restore
    // lands): reporting it would read every post above the saved one (UX-2).
    guard !(source.pendingRestore != nil && source.pendingRestoreHolds),
      let reference = compensationReference()
    else { return }
    let anchor = TimelineAnchor(rowID: reference.id, offset: reference.offset)
    if source.readingAnchor != anchor { source.reportReadingAnchor(anchor, afterFillKeeping: keptBelowFill) }
  }
}

extension CollectionTimelineController: TimelineRowPlacement {
  func rulerOffset(of id: TimelineRowID) -> CGFloat? {
    guard let index = indexByID[id], index < layout.count else { return nil }
    return layout.top(of: index) - rulerY
  }

  func shows(_ id: TimelineRowID, atRulerOffset offset: CGFloat) -> Bool {
    indexByID[id].map { shows(row: $0, atRulerOffset: offset) } ?? false
  }
}
