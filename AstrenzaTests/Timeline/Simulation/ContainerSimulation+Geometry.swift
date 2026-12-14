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

  /// Why the pinned row `id`, out of view now and expected with its top at `top` (window coordinates), is measured
  /// there even off screen: a batch's rule `kept` it; or the batch, not the scroll, took it out of view (at the height
  /// it had before the frame's batches, the commanded motion alone leaves it in view, or it was not in the list then).
  /// `nil`: the scroll alone took it away.
  func offScreenJudgement(_ id: TimelineRowID, top: Double, _ kept: Bool, _ rowsBefore: RowsBefore) -> String? {
    if kept { return "kept off screen" }
    guard let index = rowsBefore.ids.firstIndex(of: id), index < rowsBefore.heights.count else {
      return "out of view, not in the list before the frame"
    }
    let viewport = viewport
    let overlap =
      min(top + Double(rowsBefore.heights[index]), Double(viewport.maxY)) - max(top, Double(viewport.minY))
    return overlap > ProbeViewport.visibilityTolerance ? "taken out of view by a batch" : nil
  }
}
