import Foundation

/// Calibrates the fling decay factor per run from growth-free frames.
public enum DecayCalibration {
  /// Nominal `UIScrollView.DecelerationRate.normal` per millisecond.
  public static let nominal = 0.998

  /// Per-millisecond decay of a fling phase: Theil-Sen fit of ln(|d| / dt) over time, i.e. the median
  /// slope over pairs of intervals at least `minimumSpan` ms apart. Per-frame ratios do not work:
  /// displacements are pixel aligned, so consecutive frames often repeat and their ratio is exactly 1.
  ///
  /// Uses intervals of the same anchor, in the fling's direction, with |d| >= `minimumDisplacement`.
  /// Excluded: the lift interval (sample 0 to 1, see `FlingJudge`), intervals touching a sample with a
  /// height change, and hitch-window samples (`FlingJudge.excusedSamples`). `nil` when fewer than five
  /// intervals qualify or no pair spans `minimumSpan`.
  public static func calibrate(
    samples: [ProbeSample], minimumDisplacement: Double = 1.0, minimumSpan: Double = 150
  ) -> Double? {
    let excused = FlingJudge.excusedSamples(timestamps: samples.map(\.timestamp))
    var points: [(time: Double, logSpeed: Double)] = []
    var direction: Double?
    for index in samples.indices.dropFirst(2) where !excused[index] {
      let sample = samples[index]
      let previous = samples[index - 1]
      guard let anchor = sample.topAnchor, let minY = anchor.minY, let last = previous.topAnchor,
        let lastY = last.minY, last.rowID == anchor.rowID, !sample.heightChangeApplied,
        !previous.heightChangeApplied
      else { continue }
      let displacement = minY - lastY
      let elapsedMs = (sample.timestamp - previous.timestamp) * 1_000
      guard abs(displacement) >= minimumDisplacement, elapsedMs > 0 else { continue }
      let sign: Double = displacement > 0 ? 1 : -1
      if direction == nil { direction = sign }
      guard sign == direction else { continue }
      points.append(((sample.timestamp + previous.timestamp) * 500, log(abs(displacement) / elapsedMs)))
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
  /// The top anchor: the first row whose top is at or below the ruler, else the row containing the
  /// ruler. Returns the row and its offset from the ruler (`minY - rulerY`).
  public static func topAnchor(rows: [RowFrame], rulerY: Double) -> (frame: RowFrame, offset: Double)? {
    let visible = rows.filter { $0.height > 0 }.sorted { $0.minY < $1.minY }
    if let first = visible.first(where: { $0.minY >= rulerY }) {
      return (first, first.minY - rulerY)
    }
    if let containing = visible.last(where: { $0.minY <= rulerY && $0.minY + $0.height > rulerY }) {
      return (containing, containing.minY - rulerY)
    }
    return nil
  }

  /// The secondary anchor: the first row whose top is at or below the viewport's middle.
  public static func midAnchor(rows: [RowFrame], viewport: ProbeViewport) -> RowFrame? {
    let middle = (viewport.minY + viewport.maxY) / 2
    return rows.filter { $0.height > 0 && $0.minY >= middle && $0.minY < viewport.maxY }.min { $0.minY < $1.minY }
  }

  /// The secondary anchor of a phase that holds two anchors: `midAnchor`, else the lowest row whose top
  /// is inside the viewport, never the top anchor. `nil` when no other row starts inside the viewport.
  public static func secondaryAnchor(
    rows: [RowFrame], viewport: ProbeViewport, excluding topID: TimelineRowID?
  ) -> RowFrame? {
    let others = rows.filter { $0.rowID != topID }
    if let mid = midAnchor(rows: others, viewport: viewport) { return mid }
    return others.filter { $0.height > 0 && $0.minY >= viewport.minY && $0.minY < viewport.maxY }
      .max { $0.minY < $1.minY }
  }
}
