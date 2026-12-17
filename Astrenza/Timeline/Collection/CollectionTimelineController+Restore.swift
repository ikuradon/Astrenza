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
  func applyPendingRestore() {
    guard let anchor = source.pendingRestore, let collectionView, let heightCache,
      collectionView.bounds.height > 0, let index = indexByID[anchor.rowID], let row = source.row(anchor.rowID)
    else { return }
    let height = heightCache.measure(row)
    layout.updateHeights([index: height])
    layout.commitHeightChanges(offsetAdjustment: 0)
    // A relaunch restore: from here on the restored row is the compensation reference (measuring around it
    // included). A jump (setup, or a future "jump to post") holds nothing: rule R6 picks the reference.
    restoredReference = source.pendingRestoreHolds ? Reference(id: anchor.rowID, offset: anchor.offset) : nil
    let reservation = EndReservation(reference: Reference(id: anchor.rowID, offset: anchor.offset), overscroll: 0)
    let place = {
      self.reserveEndSpace(reservation, report: true)
      self.setOffsetY(self.layout.top(of: index) - anchor.offset - self.barInsets.top)
    }
    place()
    ensureMeasured()
    place()
    source.didRestore()
    source.readingAnchor = anchor
  }

  /// Reports the compensation reference as the reading position: the restored row at its saved offset while
  /// it holds (so a relaunch before the user acts restores the same saved position, TL-1 b), else the top
  /// anchor. Nothing while a relaunch restore is still pending.
  func reportReadingAnchor() {
    // While a relaunch restore waits for its row, the list shows a position nobody read (its top, before the restore
    // lands): reporting it would read every post above the saved one (UX-2).
    guard !(source.pendingRestore != nil && source.pendingRestoreHolds),
      let reference = compensationReference()
    else { return }
    let anchor = TimelineAnchor(rowID: reference.id, offset: reference.offset)
    if source.readingAnchor != anchor { source.readingAnchor = anchor }
  }
}

extension CollectionTimelineController: TimelineRowPlacement {
  func rulerOffset(of id: TimelineRowID) -> CGFloat? {
    guard let index = indexByID[id], index < layout.count else { return nil }
    return layout.top(of: index) - rulerY
  }
}
