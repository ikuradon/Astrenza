import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// The container's layout and bounds at one moment (content coordinates), for judging positions afterwards.
@MainActor
struct LayoutSnapshot {
  let bounds: CGRect
  /// The container's `barInsets`: the visible area is the bounds less these, and its top is the ruler.
  let insets: UIEdgeInsets
  private let ids: [TimelineRowID]
  private let indexByID: [TimelineRowID: Int]
  private let tops: [CGFloat]
  private let heights: [CGFloat]
  /// The device's pixels per point: UIKit holds the content offset on this grid.
  private let scale: CGFloat

  init(controller: CollectionTimelineController) {
    bounds = controller.collectionView?.bounds ?? .zero
    insets = controller.barInsets
    scale = controller.view.window?.screen.scale ?? controller.traitCollection.displayScale
    ids = controller.ids
    indexByID = controller.indexByID
    heights = controller.layout.heights
    tops = controller.layout.tops
  }

  /// The ruler in content coordinates (the container's `rulerY`).
  var ruler: CGFloat { bounds.minY + insets.top }

  func frame(of id: TimelineRowID) -> CGRect? {
    guard let index = indexByID[id], index < heights.count else { return nil }
    return CGRect(x: 0, y: tops[index], width: bounds.width, height: heights[index])
  }

  /// Row `id`'s top minus the ruler: what the container keeps when it keeps the row in place.
  func offset(of id: TimelineRowID) -> Double? {
    frame(of: id).map { Double($0.minY - ruler) }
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

  /// R6's pick over the container's visible area (the bounds less `insets`), as `currentReference()` picks it.
  var anchor: TimelineRowID? {
    topAnchor(rulerY: ruler, bottomY: bounds.maxY - insets.bottom)?.frame.rowID
  }

  /// Row `id`, kept with its top `offset` from the ruler, would show more than the picker's tolerance of itself in the
  /// visible area, where UIKit places it (`placedOffset(of:at:)`).
  func shows(_ id: TimelineRowID, at offset: Double) -> Bool {
    guard let frame = frame(of: id) else { return false }
    let visible = Double(bounds.height - insets.top - insets.bottom)
    let placed = placedOffset(of: id, at: offset)
    return min(placed + Double(frame.height), visible) - max(placed, 0) > ProbeViewport.visibilityTolerance
  }

  /// Where row `id` shows, as its top's offset from the ruler, when the container keeps it `offset` from the ruler: the
  /// content offset that does so, rounded to the nearest device pixel as UIKit holds it, plus the bars' inset, which
  /// need not be on that grid.
  func placedOffset(of id: TimelineRowID, at offset: Double) -> Double {
    guard let frame = frame(of: id) else { return offset }
    let contentOffset = frame.minY - CGFloat(offset) - insets.top
    return Double(frame.minY - (contentOffset * scale).rounded() / scale - insets.top)
  }

  /// The last row that `matches`.
  func lastRow(where matches: (TimelineRowID) -> Bool) -> TimelineRowID? {
    ids.last(where: matches)
  }

  /// The nearest row below `id` (`below`), else above it, that is not in `skipped`.
  func nearestRow(to id: TimelineRowID, below: Bool, skipping skipped: Set<TimelineRowID>) -> TimelineRowID? {
    rows(from: id, below: below, skipping: skipped).first
  }

  /// The rows below `id` (`below`, in order down to the last row), else above it (in order up to the first row), that
  /// are not in `skipped`.
  func rows(from id: TimelineRowID, below: Bool, skipping skipped: Set<TimelineRowID>) -> [TimelineRowID] {
    guard let index = indexByID[id], index < ids.count else { return [] }
    let candidates = below ? Array(ids[(index + 1)...]) : ids[..<index].reversed()
    return candidates.filter { !skipped.contains($0) }
  }

  /// The same rows in the same order, heights and bounds: nothing moved or changed size since `other` was taken.
  func isSameLayout(as other: LayoutSnapshot?) -> Bool {
    guard let other else { return false }
    return bounds == other.bounds && insets == other.insets && ids == other.ids && heights == other.heights
  }
}
