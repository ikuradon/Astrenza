import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Two rows, the lesser id first, so a gap keeps its sign whatever order the samples list them in.
  private struct FlingRowPair: Hashable {
    let first: TimelineRowID
    let second: TimelineRowID
  }

  /// The measured gaps between two rows over their run of consecutive samples (`judgeRowGaps`): the lowest and the
  /// highest.
  private struct FlingGapRun {
    var low: Double
    var high: Double

    init(_ gap: Double) {
      low = gap
      high = gap
    }

    mutating func add(_ gap: Double) {
      low = min(low, gap)
      high = max(high, gap)
    }
  }

  /// Rows against each other in a fling, an extra failure condition on top of the chain's judgement: it can fail a
  /// phase the chain passes, never pass one it fails. The rows are those the probe observes once in a sample: every
  /// row on screen, and the cells the list keeps ready just off it. Outside mutation windows every such row moves
  /// exactly as every other in the recorded flings.
  extension DeviationEvaluator {
    /// The step from `previous` to `sample` of every row seen once in both, in `sample`'s order.
    static func rowSteps(from previous: ProbeSample, to sample: ProbeSample) -> [(row: TimelineRowID, step: Double)] {
      var seen = Set<TimelineRowID>()
      return sample.rows.compactMap { row in
        guard seen.insert(row.rowID).inserted, let after = sample.uniqueRow(row.rowID),
          let before = previous.uniqueRow(row.rowID)
        else { return nil }
        return (row.rowID, after.minY - before.minY)
      }
    }

    /// No row moves against another: for every two rows seen once in consecutive samples, the measured gap between
    /// their tops, over their run of such samples, must not range over more than the threshold. The lowest and the
    /// highest gap measured are compared directly, never a sum of steps, whose rounding would fail a change of
    /// exactly the threshold; `FlingJudge.geometryNoise` above it is still the threshold. A pair is the same two rows
    /// throughout, across every handoff of the pin: the post being read against each row around it, and every other
    /// row, the post a handoff hands over (already off screen) included.
    ///
    /// A mutation window may move rows against each other (a batch that changes a height), so every run starts again
    /// after one; a run also ends where either row is not seen once in two consecutive samples. Only a failure is
    /// recorded, at the sample where the range first exceeds the threshold or grows past it again.
    func judgeRowGaps(_ context: inout PhaseContext) {
      guard judgesRowGaps else { return }
      let samples = context.phase.samples
      var runs: [FlingRowPair: FlingGapRun] = [:]
      for index in samples.indices.dropFirst() {
        guard !context.windows[index] else {
          runs = [:]
          continue
        }
        let (previous, sample) = (samples[index - 1], samples[index])
        let rows = Self.rowSteps(from: previous, to: sample).map(\.row).sorted()
        var next: [FlingRowPair: FlingGapRun] = [:]
        var exceeded = 0.0
        for (offset, first) in rows.enumerated() {
          for second in rows[(offset + 1)...] {
            guard let firstNow = sample.uniqueRow(first), let secondNow = sample.uniqueRow(second),
              let firstBefore = previous.uniqueRow(first), let secondBefore = previous.uniqueRow(second)
            else { continue }
            let pair = FlingRowPair(first: first, second: second)
            let gap = secondNow.minY - firstNow.minY
            var run = runs[pair] ?? FlingGapRun(secondBefore.minY - firstBefore.minY)
            let spread = run.high - run.low
            run.add(gap)
            next[pair] = run
            if run.high - run.low > max(spread, threshold) + FlingJudge.geometryNoise {
              exceeded = max(exceeded, run.high - run.low)
            }
          }
        }
        runs = next
        if exceeded > 0 { context.record(exceeded, threshold: threshold, anchor: "rows", sample: index) }
      }
    }

    /// A drag or fling sample that shows a row more than once cannot attribute that row's position: the chain, the
    /// handoff checks and the row gaps each read a row only where it is seen once, and would skip the very sample in
    /// which a visible post jumped. Inconclusive, never a pass. No saved gate run showed one.
    func checkRowsSeenOnce(_ context: inout PhaseContext) {
      for (index, sample) in context.phase.samples.enumerated() {
        var seen = Set<TimelineRowID>()
        if sample.rows.contains(where: { !seen.insert($0.rowID).inserted }) {
          context.fail(.rowObservedTwice, anchor: "rows", sample: index)
          return
        }
      }
    }
  }
#endif
