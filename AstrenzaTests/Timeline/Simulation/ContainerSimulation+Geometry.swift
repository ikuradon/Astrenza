import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// The simulation's view of the laid-out geometry, in window coordinates as the app's probe sees it.
extension ContainerSimulation {
  /// The visible region in window coordinates (the list's own frame, as the app's probe sees it); its top is the
  /// ruler. Not inset by the refresh control's inset (added to the content inset while it refreshes).
  var viewport: CGRect {
    collectionView.convert(collectionView.bounds.inset(by: controller.barInsets), to: window)
  }

  /// Laid-out cells in window coordinates.
  func rowFrames() -> [RowFrame] {
    let collectionView = collectionView
    return collectionView.indexPathsForVisibleItems.sorted().compactMap { indexPath in
      guard indexPath.item < controller.ids.count, let cell = collectionView.cellForItem(at: indexPath) else {
        return nil
      }
      let frame = collectionView.convert(cell.frame, to: window)
      return RowFrame(rowID: controller.ids[indexPath.item], minY: Double(frame.minY), height: Double(frame.height))
    }
  }

  /// Rows that overlap the viewport by more than the visibility tolerance.
  func visibleRows() -> [RowFrame] {
    let viewport = viewport
    let tolerance = ProbeViewport.visibilityTolerance
    return rowFrames().filter {
      min($0.minY + $0.height, Double(viewport.maxY)) - max($0.minY, Double(viewport.minY)) > tolerance
    }
  }

  /// The probe's top anchor in the laid-out geometry and its offset from the ruler.
  func topAnchor() -> (frame: RowFrame, offset: Double)? {
    AnchorPicker.topAnchor(rows: visibleRows(), rulerY: Double(viewport.minY), bottomY: Double(viewport.maxY))
  }

  /// Laid-out heights of every measured row.
  func measuredHeights() -> [TimelineRowID: CGFloat] {
    guard let cache = controller.heightCache, controller.layout.count == controller.ids.count else { return [:] }
    var heights: [TimelineRowID: CGFloat] = [:]
    for (index, id) in controller.ids.enumerated() where cache.isMeasured(id) {
      heights[id] = controller.layout.heights[index]
    }
    return heights
  }

  /// Every cell on screen is drawn at its row's layout frame (UIKit holds no stale attributes).
  func checkCellsAtLayoutFrames() {
    let collectionView = collectionView
    let layout = controller.layout
    let stale = collectionView.indexPathsForVisibleItems.sorted().compactMap { indexPath -> String? in
      guard indexPath.item < layout.count, let cell = collectionView.cellForItem(at: indexPath) else { return nil }
      let expected = layout.frame(of: indexPath.item)
      guard
        abs(expected.minY - cell.frame.minY) > Self.geometryNoise
          || abs(expected.height - cell.frame.height) > Self.geometryNoise
      else { return nil }
      return "\(controller.ids[indexPath.item].rawValue) drawn at \(Self.format(Double(cell.frame.minY)))"
        + "+\(Self.format(Double(cell.frame.height))), layout \(Self.format(Double(expected.minY)))"
        + "+\(Self.format(Double(expected.height)))"
    }
    guard !stale.isEmpty else { return }
    record(.cellOffLayout, stale.joined(separator: "; "))
  }

  /// The row taking the pin over sits where it was before the frame's scroll, moved by the scroll alone: the handoff
  /// expects it from the layout after the scroll, so a movement the container made while it handled the scroll would
  /// otherwise pass. The old pin is not judged instead: the rows the scroll measures can move it, off screen, as they
  /// should.
  func checkScrollStep(
    of id: TimelineRowID, userMotion: Double, beforeScroll: LayoutSnapshot, geometry: LayoutSnapshot
  ) {
    // The scroll step adds and removes no rows, so a row without a place before it cannot be accepted where it is.
    guard let before = beforeScroll.top(of: id), let after = geometry.top(of: id) else {
      record(.anchorMoved, "\(id.rawValue) has no place in the layout before the scroll; \(state())")
      return
    }
    let deviation = after - before - userMotion
    noteDeviation(deviation)
    guard abs(deviation) > Double(Self.threshold) else { return }
    record(.anchorMoved, "\(id.rawValue) off by \(Self.format(deviation)) pt in the scroll step; \(state())")
  }

  /// The container's state for a violation message: offset, the controller's reference, this frame's batches.
  func state() -> String {
    let reference = controller.currentReference().map { "\($0.id.rawValue)@\(Self.format(Double($0.offset)))" }
    let top = topAnchor().map { "\($0.frame.rowID.rawValue)@\(Self.format($0.offset))" }
    let batches = frameBatches.map { batch in
      let growth = batch.heightChanges.map { "\($0.key.rawValue):\($0.value.map { Self.format($0) } ?? "?")" }
      return
        "{+\(batch.insertedIDs.count) -\(batch.removedIDs.count) growth [\(growth.sorted().joined(separator: " "))]"
        + " scroll \(Self.format(Double(batch.scrollDelta)))}"
    }
    return "offset \(Self.format(Double(collectionView.contentOffset.y))) reference \(reference ?? "none") "
      + "top \(top ?? "none") momentum \(momentum.isDecelerating)/\(momentum.isTracking) "
      + "batches \(batches.joined(separator: " "))"
  }
}
