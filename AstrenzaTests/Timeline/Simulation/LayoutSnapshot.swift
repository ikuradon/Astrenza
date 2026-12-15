import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// The container's layout and bounds at one moment (content coordinates), for judging positions afterwards.
@MainActor
struct LayoutSnapshot {
  let bounds: CGRect
  private let ids: [TimelineRowID]
  private let indexByID: [TimelineRowID: Int]
  private let tops: [CGFloat]
  private let heights: [CGFloat]

  init(controller: CollectionTimelineController) {
    bounds = controller.collectionView?.bounds ?? .zero
    ids = controller.ids
    indexByID = controller.indexByID
    heights = controller.layout.heights
    tops = controller.layout.tops
  }

  /// The rows and their heights: the layout the frame's batches meet, with every row the scroll measured.
  var rows: ContainerSimulation.RowsBefore { (ids, heights) }

  func frame(of id: TimelineRowID) -> CGRect? {
    guard let index = indexByID[id], index < heights.count else { return nil }
    return CGRect(x: 0, y: tops[index], width: bounds.width, height: heights[index])
  }

  /// Row `id`'s top from the top of the bounds: where the screen shows it, whatever the content offset.
  func top(of id: TimelineRowID) -> Double? {
    frame(of: id).map { Double($0.minY - bounds.minY) }
  }

  /// Whether row `id` reaches into the visible area (the bounds less `insets`) by more than the visibility tolerance.
  func shows(_ id: TimelineRowID, insets: UIEdgeInsets) -> Bool {
    guard let frame = frame(of: id) else { return false }
    let overlap = min(frame.maxY, bounds.maxY - insets.bottom) - max(frame.minY, bounds.minY + insets.top)
    return Double(overlap) > ProbeViewport.visibilityTolerance
  }

  /// The R6 top anchor (`AnchorPicker.topAnchor`) of the rows that reach between `rulerY` and `bottomY` by more than
  /// the visibility tolerance, in content coordinates, with its offset from the ruler.
  func topAnchor(rulerY: CGFloat, bottomY: CGFloat) -> (frame: RowFrame, offset: Double)? {
    guard ids.count == heights.count else { return nil }
    let tolerance = ProbeViewport.visibilityTolerance
    let rows = ids.indices.compactMap { index -> RowFrame? in
      let minY = Double(tops[index])
      let height = Double(heights[index])
      guard min(minY + height, Double(bottomY)) - max(minY, Double(rulerY)) > tolerance else { return nil }
      return RowFrame(rowID: ids[index], minY: minY, height: height)
    }
    return AnchorPicker.topAnchor(rows: rows, rulerY: Double(rulerY), bottomY: Double(bottomY))
  }
}
