import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Hitch and stall windows of a fling (`FlingJudge`).
  extension FlingJudge {
    /// Excused samples of a fling from its origin on (`from`): each late sample by interval, and each stall
    /// (`stalled`), with the next `windowLength - 1` samples. A stall is treated like a late frame: the
    /// scroll view's deceleration skipped a frame and advances twice in the next. Windows chain. A stall
    /// right after an observed presentation change opens no window and is never excused, even when it is
    /// late or falls in another window (`nonExcusableStalls`): it is judged against the trajectory.
    /// This is the rule before post-change windows (`FlingSampleClasses`), which still uses it for the decay
    /// calibration and the excused-sample count.
    static func excusedSamples(
      samples: [ProbeSample], chain: AnchorChain, from lift: Int, windows: MutationWindows
    ) -> [Bool] {
      var excused = Array(repeating: false, count: samples.count)
      let late = excusedSamples(timestamps: samples[lift...].map(\.timestamp))
      for (offset, isExcused) in late.enumerated() where isExcused { excused[lift + offset] = true }
      let nonExcusable = Set(nonExcusableStalls(samples: samples, chain: chain, from: lift, windows: windows))
      for index in stalledSamples(samples: samples, chain: chain, from: lift, windows: windows)
      where !nonExcusable.contains(index) {
        for window in index..<min(index + windowLength, samples.count) { excused[window] = true }
      }
      for index in nonExcusable { excused[index] = false }
      excused[lift] = false
      return excused
    }

    /// Stalls on the sample right after an observed presentation change: never excused.
    static func nonExcusableStalls(
      samples: [ProbeSample], chain: AnchorChain, from lift: Int, windows: MutationWindows
    ) -> [Int] {
      let changes = Set(windows.observedChanges)
      return stalledSamples(samples: samples, chain: chain, from: lift, windows: windows).filter {
        changes.contains($0 - 1)
      }
    }

    /// Intervals of uncontaminated motion the stall predictor uses, and how far back it looks for them.
    static let stallPredictorIntervals = 3
    static let stallPredictorLookback = 12

    /// Stalls after the origin: samples whose observed chain motion is below `stallMotion` while the motion
    /// predicted for that frame exceeds `stallPredictedMotion`. The prediction extrapolates the mean
    /// velocity over the latest `stallPredictorIntervals` intervals of uncontaminated motion before the
    /// sample (both ends with chain positions in one segment, outside every mutation window and without an
    /// observed presentation change; within `stallPredictorLookback` samples) through the nominal decay,
    /// from the end of the latest of them over the sample's own interval. Height changes do not exempt a
    /// sample: a height change on a stalled (excused) sample makes the phase inconclusive.
    static func stalledSamples(
      samples: [ProbeSample], chain: AnchorChain, from lift: Int, windows: MutationWindows
    ) -> [Int] {
      let changes = Set(windows.observedChanges)
      func clean(_ index: Int) -> Bool {
        chain.positions[index] != nil && !windows[index] && !changes.contains(index)
      }
      var stalls: [Int] = []
      for index in (lift + 1)..<samples.count where index >= 4 {
        guard let now = chain.positions[index], let before = chain.positions[index - 1],
          !chain.startsSegment(index), abs(now - before) < stallMotion - geometryNoise
        else { continue }
        var moved = 0.0
        var span = 0.0
        var latest: Int?
        var count = 0
        var end = index - 1
        while count < stallPredictorIntervals, end >= 1, end >= index - stallPredictorLookback {
          defer { end -= 1 }
          guard clean(end), clean(end - 1), !chain.startsSegment(end), let current = chain.positions[end],
            let previous = chain.positions[end - 1]
          else { continue }
          moved += abs(current - previous)
          span += (samples[end].timestamp - samples[end - 1].timestamp) * 1_000
          latest = latest ?? end
          count += 1
        }
        guard count == stallPredictorIntervals, span > 0, let latest else { continue }
        let decayed = pow(DecayCalibration.nominal, (samples[index - 1].timestamp - samples[latest].timestamp) * 1_000)
        let elapsed = (samples[index].timestamp - samples[index - 1].timestamp) * 1_000
        let predicted = moved / span * decayed * decayShape(elapsedMs: elapsed, decay: DecayCalibration.nominal)
        if predicted > stallPredictedMotion { stalls.append(index) }
      }
      return stalls
    }
  }
#endif
