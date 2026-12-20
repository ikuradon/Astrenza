import TimelineSources

// Debug builds on the simulator only (decision 0002, M2b-6b part 2): the real-data mode of the local gate.
#if DEBUG
  /// What one attempt of the home replay's fling step replays in its coast, while the list decelerates fast enough with
  /// no finger on it. The first attempt replays the trace's batches until the list holds a top insert. An attempt after
  /// it first stores a spare top insert of the trace (`HomeReplayFeed.coastInsert()`), then replays like the first:
  /// an earlier attempt that did not count (a touch gap) still held the trace's insert, and without the spare a later
  /// attempt that counts can find no top insert left in the trace to hold. The spare goes through the same path as the
  /// trace's (received, held while the list decelerates, applied in the release at the stop), and the attempt's
  /// requirement is met only when it was (`HomeHoldRecorder.spare`).
  struct HomeReplayCoast {
    let attempt: Int
    /// The spare is still to be stored (an attempt after the first, before its first coast frame).
    private(set) var sparePending: Bool

    /// `rearms` false: every attempt replays only the trace, as the replay did before it held spares (the tests'
    /// control).
    init(attempt: Int, rearms: Bool = true) {
      self.attempt = attempt
      sparePending = rearms && attempt > 1
    }

    /// Frame steps to replay in a frame where the coast is open: none once the list holds a top insert of the attempt;
    /// one while the spare is still to be stored, whatever the trace has left; else up to the trace's next batch, and
    /// none once every batch was replayed.
    func steps(holdsInsert: Bool, virtualTime: Int64, nextBatchAt: Int64?) -> Int {
      guard !holdsInsert else { return 0 }
      if sparePending { return 1 }
      guard let next = nextBatchAt else { return 0 }
      return HomeReplayClock.steps(from: virtualTime, to: next)
    }

    /// Whether this frame's replay stores the spare first (once per attempt).
    mutating func takeSpare() -> Bool {
      defer { sparePending = false }
      return sparePending
    }
  }
#endif
