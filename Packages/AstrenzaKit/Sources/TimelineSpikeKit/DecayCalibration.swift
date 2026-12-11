import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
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
        for second in points.indices.dropFirst(first + 1) where points[second].time - points[first].time >= minimumSpan
        {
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
#endif
