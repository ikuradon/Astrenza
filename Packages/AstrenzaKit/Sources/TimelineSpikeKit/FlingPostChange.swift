import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Which samples of a fling are excused in hitch windows, and which lie in a post-change window
  /// (`FlingJudge`).
  ///
  /// Post-change window: from the sample after an observed presentation change
  /// (`MutationWindows.observedChanges`) through the first clean on-time sample at or after the
  /// `postChangeMinimumSamples`th sample after it (to the end of the phase when none follows): the window
  /// covers at least that many samples, and a late, stalled or mutation-affected sample at its end extends
  /// it, however clean the samples before were. A clean on-time sample has a chain position in the same
  /// segment as the previous sample, is not late, not a detected stall, not mutation-affected and not itself
  /// an observed change. Samples in a post-change window are never excused, whatever the stall predictor
  /// says (it needs `stallPredictorIntervals` clean intervals before a sample, so it cannot see a stall two
  /// samples after a change), and open no hitch window; hitch windows opened before the change do not cover
  /// them. Each is judged on the fitted trajectory at its own timestamp (`FlingWalker`): a late frame passes
  /// only when its content is where the deceleration is at that time, and a stall or near-stall next to a
  /// height change fails like a stall right after it.
  struct FlingSampleClasses {
    /// The interval before the sample is longer than `FlingJudge.lateFactor` x the median (from the origin).
    let late: [Bool]
    /// Detected stalls (`FlingJudge.stalledSamples`).
    let stalled: [Int]
    let cleanOnTime: [Bool]
    let postChange: [Bool]
    /// Excused samples (judged in the envelope).
    let excused: [Bool]
    /// Samples left out of the decay calibration: every hitch and stall window, as before the post-change
    /// rule (calibration excludes disturbed intervals; it excuses nothing).
    let calibrationExcluded: [Bool]
    /// Stalls the judge never excuses: those in a post-change window.
    let unexcusedStalls: [Int]

    /// `postChangeRule == false` restores the earlier rule (only a stall right after an observed change is
    /// never excused); tests use it to show what the rule catches.
    init(samples: [ProbeSample], chain: AnchorChain, from origin: Int, windows: MutationWindows, postChangeRule: Bool) {
      let count = samples.count
      let stalled = FlingJudge.stalledSamples(samples: samples, chain: chain, from: origin, windows: windows)
      let legacy = FlingJudge.excusedSamples(samples: samples, chain: chain, from: origin, windows: windows)
      var late = Array(repeating: false, count: count)
      for (offset, isLate) in FlingJudge.lateSamples(timestamps: samples[origin...].map(\.timestamp)).enumerated() {
        late[origin + offset] = isLate
      }
      self.late = late
      self.stalled = stalled
      calibrationExcluded = legacy
      guard postChangeRule else {
        cleanOnTime = Array(repeating: false, count: count)
        postChange = Array(repeating: false, count: count)
        excused = legacy
        unexcusedStalls = FlingJudge.nonExcusableStalls(samples: samples, chain: chain, from: origin, windows: windows)
        return
      }
      let changes = Set(windows.observedChanges)
      let stalls = Set(stalled)
      let clean = (0..<count).map { index in
        index > 0 && chain.positions[index] != nil && chain.positions[index - 1] != nil && !chain.startsSegment(index)
          && !late[index] && !stalls.contains(index) && !windows[index] && !changes.contains(index)
      }
      var postChange = Array(repeating: false, count: count)
      for change in windows.observedChanges where change + 1 < count {
        let span = change + FlingJudge.postChangeMinimumSamples
        let end = span < count ? ((span..<count).first { clean[$0] } ?? count - 1) : count - 1
        for index in (change + 1)...end { postChange[index] = true }
      }
      var excused = Array(repeating: false, count: count)
      for index in (origin + 1)..<max(origin + 1, count)
      where (late[index] || stalls.contains(index)) && !postChange[index] {
        for covered in index..<min(index + FlingJudge.windowLength, count) { excused[covered] = true }
      }
      for index in 0..<count where postChange[index] || index <= origin { excused[index] = false }
      cleanOnTime = clean
      self.postChange = postChange
      self.excused = excused
      unexcusedStalls = stalled.filter { postChange[$0] }
    }
  }

  extension FlingJudge {
    /// Samples judged after an observed presentation change at least: the window closes on the first clean
    /// on-time sample at or after the fourth sample after the change (see `FlingSampleClasses`), so a stall
    /// up to four samples after it, behind clean samples, is never excused.
    static let postChangeMinimumSamples = 4

    /// Late samples: the interval before the sample exceeds `lateFactor` x the median interval. Sample 0 has
    /// no interval; fewer than three samples have no median to compare with.
    static func lateSamples(timestamps: [Double]) -> [Bool] {
      var late = Array(repeating: false, count: timestamps.count)
      guard timestamps.count > 2 else { return late }
      let median = medianInterval(timestamps: timestamps)
      for index in 1..<timestamps.count where timestamps[index] - timestamps[index - 1] > lateFactor * median {
        late[index] = true
      }
      return late
    }
  }
#endif
