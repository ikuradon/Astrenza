import Foundation

/// Calibrates the fling decay factor per run from growth-free frames.
public enum DecayCalibration {
  /// Nominal `UIScrollView.DecelerationRate.normal` per millisecond.
  public static let nominal = 0.998

  /// Per-millisecond decay of a fling phase: Theil-Sen fit of ln(|d| / dt) over time, i.e. the median
  /// slope over pairs of intervals at least `minimumSpan` ms apart. Per-frame ratios do not work:
  /// displacements are pixel aligned, so consecutive frames often repeat and their ratio is exactly 1.
  ///
  /// Uses chain intervals (`positions`, continuous across handoffs) in the fling's direction with
  /// |d| >= `minimumDisplacement`. Excluded: intervals with an excused sample (hitch window) at either
  /// end, intervals touching a sample with a layout change, and intervals with a missing position. `nil`
  /// when fewer than five intervals qualify or no pair spans `minimumSpan`.
  public static func calibrate(
    timestamps: [Double], positions: [Double?], excused: [Bool], changed: [Bool], minimumDisplacement: Double = 1.0,
    minimumSpan: Double = 150
  ) -> Double? {
    var points: [(time: Double, logSpeed: Double)] = []
    var direction: Double?
    for index in timestamps.indices.dropFirst() where !excused[index] && !excused[index - 1] {
      guard let now = positions[index], let before = positions[index - 1], !changed[index], !changed[index - 1]
      else { continue }
      let displacement = now - before
      let elapsedMs = (timestamps[index] - timestamps[index - 1]) * 1_000
      guard abs(displacement) >= minimumDisplacement, elapsedMs > 0 else { continue }
      let sign: Double = displacement > 0 ? 1 : -1
      if direction == nil { direction = sign }
      guard sign == direction else { continue }
      points.append(((timestamps[index] + timestamps[index - 1]) * 500, log(abs(displacement) / elapsedMs)))
    }
    guard points.count >= 5 else { return nil }
    var slopes: [Double] = []
    for first in points.indices {
      for second in points.indices.dropFirst(first + 1) where points[second].time - points[first].time >= minimumSpan {
        slopes.append((points[second].logSpeed - points[first].logSpeed) / (points[second].time - points[first].time))
      }
    }
    guard !slopes.isEmpty else { return nil }
    slopes.sort()
    return exp(slopes[slopes.count / 2])
  }

  /// Same-anchor calibration of plain samples (one pinned anchor, no handoffs), for tests and tools.
  public static func calibrate(samples: [ProbeSample]) -> Double? {
    let positions = samples.map { $0.topAnchor?.minY }
    return calibrate(
      timestamps: samples.map(\.timestamp), positions: positions,
      excused: FlingJudge.excusedSamples(timestamps: samples.map(\.timestamp)),
      changed: samples.map { $0.heightChangeApplied || !$0.changedRows.isEmpty })
  }
}

/// A row's marker frame, for anchor picking.
public struct RowFrame: Hashable, Sendable {
  public let rowID: TimelineRowID
  public let minY: Double
  public let height: Double

  public init(rowID: TimelineRowID, minY: Double, height: Double) {
    self.rowID = rowID
    self.minY = minY
    self.height = height
  }
}

/// Picks anchors with the binding rule shared by every implementation.
public enum AnchorPicker {
  /// The top anchor (anchor rule R6, owner decision 2026-12-08, decision 0002). The ruler is the top edge of
  /// the visible area (`rulerY`), which ends at `bottomY`. The row that contains the ruler is the anchor while
  /// it is more than half visible: its visible part below the ruler (clipped at `bottomY`) is strictly more
  /// than half of its own height, or strictly more than half of the visible area's height (a post taller
  /// than the screen that fills most of it stays the anchor). Otherwise the next visible row is the anchor;
  /// if no later row is visible, the containing row stays the anchor. Without a row containing the ruler,
  /// the first row whose top is at or below the ruler is the anchor.
  ///
  /// Returns the row and its offset from the ruler (`minY - rulerY`). "At the ruler" allows
  /// `ProbeViewport.visibilityTolerance` (content-to-window conversion noise at a large content offset puts
  /// a row placed exactly at the ruler a few 1e-10 pt above it): such a row does not contain the ruler, and a
  /// row ending within the tolerance below the ruler does not either; and "more than half" means more than half
  /// plus the tolerance, on each criterion. The container's reference, the probe,
  /// the evaluator, the simulation and the restore all pick through this function.
  public static func topAnchor(
    rows: [RowFrame], rulerY: Double, bottomY: Double
  ) -> (frame: RowFrame, offset: Double)? {
    let tolerance = ProbeViewport.visibilityTolerance
    let sorted = rows.filter { $0.height > 0 }.sorted { $0.minY < $1.minY }
    guard
      let index = sorted.lastIndex(where: {
        $0.minY < rulerY - tolerance && $0.minY + $0.height > rulerY + tolerance
      })
    else {
      return sorted.first { $0.minY >= rulerY - tolerance }.map { ($0, $0.minY - rulerY) }
    }
    let containing = sorted[index]
    let shown = min(containing.minY + containing.height, bottomY) - rulerY
    // "More than half" by more than the tolerance on each criterion: exactly half with conversion noise is not,
    // in content coordinates (the container) and in window coordinates (the probe) alike.
    if shown > containing.height / 2 + tolerance || shown > (bottomY - rulerY) / 2 + tolerance {
      return (containing, containing.minY - rulerY)
    }
    let area = ProbeViewport(minY: rulerY, maxY: bottomY)
    let next = sorted[(index + 1)...].first { area.isVisible(minY: $0.minY, height: $0.height) }
    let anchor = next ?? containing
    return (anchor, anchor.minY - rulerY)
  }

  /// `topAnchor(rows:rulerY:bottomY:)` with the viewport's top as the ruler.
  public static func topAnchor(rows: [RowFrame], viewport: ProbeViewport) -> (frame: RowFrame, offset: Double)? {
    topAnchor(rows: rows, rulerY: viewport.minY, bottomY: viewport.maxY)
  }

  /// The secondary anchor: the first row whose top is at or below the viewport's middle (same tolerance).
  public static func midAnchor(rows: [RowFrame], viewport: ProbeViewport) -> RowFrame? {
    let middle = (viewport.minY + viewport.maxY) / 2
    let tolerance = ProbeViewport.visibilityTolerance
    return rows.filter { $0.height > 0 && $0.minY >= middle - tolerance && $0.minY < viewport.maxY }
      .min { $0.minY < $1.minY }
  }

  /// The secondary anchor of a phase that holds two anchors: `midAnchor`, else the lowest row whose top
  /// is inside the viewport, else (one tall top anchor fills the viewport) the other visible row that
  /// overlaps the viewport most; never the top anchor. `nil` when no other row is visible.
  public static func secondaryAnchor(
    rows: [RowFrame], viewport: ProbeViewport, excluding topID: TimelineRowID?
  ) -> RowFrame? {
    let others = rows.filter { $0.rowID != topID && $0.height > 0 }
    if let mid = midAnchor(rows: others, viewport: viewport) { return mid }
    if let lowest = others.filter({ $0.minY >= viewport.minY && $0.minY < viewport.maxY }).max(by: { $0.minY < $1.minY }
    ) {
      return lowest
    }
    let overlap = { (row: RowFrame) in min(row.minY + row.height, viewport.maxY) - max(row.minY, viewport.minY) }
    return others.filter { viewport.isVisible(minY: $0.minY, height: $0.height) }.max { overlap($0) < overlap($1) }
  }
}
