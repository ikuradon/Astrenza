import Foundation

/// Calibrates the fling decay factor per run from growth-free frames.
public enum DecayCalibration {
  /// Nominal `UIScrollView.DecelerationRate.normal` per millisecond.
  public static let nominal = 0.998

  /// Median per-millisecond decay over consecutive growth-free frames of the same anchor whose
  /// displacements exceed `minimumDisplacement`. `nil` when too few frames qualify.
  public static func calibrate(samples: [ProbeSample], minimumDisplacement: Double = 1.0) -> Double? {
    var ratios: [Double] = []
    var previous: (anchor: AnchorObservation, time: Double)?
    var previousDisplacement: Double?
    for sample in samples {
      guard let anchor = sample.topAnchor, let minY = anchor.minY else {
        previous = nil
        previousDisplacement = nil
        continue
      }
      defer { previous = (anchor, sample.timestamp) }
      guard let last = previous, let lastY = last.anchor.minY, last.anchor.rowID == anchor.rowID,
        !sample.heightChangeApplied
      else {
        previousDisplacement = nil
        continue
      }
      let displacement = minY - lastY
      let elapsedMs = (sample.timestamp - last.time) * 1_000
      if let before = previousDisplacement, abs(before) >= minimumDisplacement,
        abs(displacement) >= minimumDisplacement,
        elapsedMs > 0, displacement / before > 0
      {
        ratios.append(pow(displacement / before, 1 / elapsedMs))
      }
      previousDisplacement = displacement
    }
    guard ratios.count >= 3 else { return nil }
    ratios.sort()
    return ratios[ratios.count / 2]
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
}
