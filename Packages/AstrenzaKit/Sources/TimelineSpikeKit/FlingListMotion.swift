import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Two rows, the lesser id first, so a gap keeps its sign whatever order the samples list them in.
  private struct FlingRowPair: Hashable {
    let first: TimelineRowID
    let second: TimelineRowID
  }

  /// The gap between two rows over their run of consecutive samples (`judgeRelativeMotion`): how much it has
  /// changed since the run began, and the lowest and highest that change reached.
  private struct FlingGapRun {
    var drift = 0.0
    var low = 0.0
    var high = 0.0

    func moved(by change: Double) -> FlingGapRun {
      let drift = drift + change
      return FlingGapRun(drift: drift, low: min(low, drift), high: max(high, drift))
    }
  }

  /// A fling's rows judged in two parts: against each other (`judgeRelativeMotion`), and together, as one list whose
  /// motion the deceleration model judges (`listMotion`). The rows are those the probe observes once in both samples
  /// of a step: every row on screen, and the cells the list keeps ready just off it. Outside mutation windows every
  /// such row moves exactly as every other in the recorded flings, so the first part needs no model and the second
  /// sees the list's motion alone, whatever one row did.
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

    /// No row moves against another: for every two rows seen once in consecutive samples, the gap between them, over
    /// their run of such samples, must not change by more than the threshold between any two samples of the run. A
    /// pair is the same two rows throughout, across every handoff of the pin: the post being read is judged against
    /// each row around it, and so is every other row, the post a handoff hands over (already off screen) included.
    /// The gap is accumulated with its sign, so a small move one way does not hide a larger one back. Judged over the
    /// whole phase, independent of any model of the motion.
    ///
    /// A mutation window may move rows against each other (a batch that changes a height), so every run starts
    /// again after one; a run also ends where either row is not seen once in two consecutive samples. Recorded at the
    /// samples where a gap changed, so a run is reported where it moved.
    func judgeRelativeMotion(_ context: inout PhaseContext) {
      guard judgesRelativeMotion else { return }
      let samples = context.phase.samples
      var runs: [FlingRowPair: FlingGapRun] = [:]
      for index in samples.indices.dropFirst() {
        guard !context.windows[index] else {
          runs = [:]
          continue
        }
        let steps = Self.rowSteps(from: samples[index - 1], to: samples[index])
        var next: [FlingRowPair: FlingGapRun] = [:]
        var spread = 0.0
        for (offset, one) in steps.enumerated() {
          for other in steps[(offset + 1)...] {
            let (first, second) = one.row < other.row ? (one, other) : (other, one)
            let pair = FlingRowPair(first: first.row, second: second.row)
            let change = first.step - second.step
            let run = (runs[pair] ?? FlingGapRun()).moved(by: change)
            next[pair] = run
            if abs(change) > FlingJudge.geometryNoise { spread = max(spread, run.high - run.low) }
          }
        }
        runs = next
        if spread > 0 { context.record(spread, threshold: threshold, anchor: "rows", sample: index) }
      }
    }

    /// `chain` with its positions following the list instead of the pinned post: each step is the step most rows seen
    /// once in both samples share (`listStep`), so a row moving against the others, the post included, is left to
    /// `judgeRelativeMotion` and the model judges what the whole list did. In a mutation window, without such a row,
    /// or where the chain's step is the list's, the chain's step is kept. Segments, links and handoffs are the
    /// chain's.
    func listMotion(of chain: AnchorChain, context: PhaseContext) -> AnchorChain {
      let samples = context.phase.samples
      var list = chain
      for index in samples.indices.dropFirst() {
        guard let now = chain.positions[index], let before = chain.positions[index - 1], !chain.startsSegment(index),
          let last = list.positions[index - 1]
        else { continue }
        let step = now - before
        list.positions[index] = last + (context.windows[index] ? step : Self.listStep(samples, at: index, chain: step))
      }
      return list
    }

    /// The step into `index` that most rows seen once in both samples share (to `FlingJudge.geometryNoise`): on a tie
    /// the one the post pinned at `index` shares, else the one the post pinned before it shares, else the first in
    /// the sample's order. `chain` when no row is seen once in both or when it is that step.
    static func listStep(_ samples: [ProbeSample], at index: Int, chain: Double) -> Double {
      var groups: [(step: Double, rows: [TimelineRowID])] = []
      for (row, step) in rowSteps(from: samples[index - 1], to: samples[index]) {
        if let group = groups.firstIndex(where: { abs($0.step - step) <= FlingJudge.geometryNoise }) {
          groups[group].rows.append(row)
        } else {
          groups.append((step, [row]))
        }
      }
      guard let most = groups.map(\.rows.count).max() else { return chain }
      let shared = groups.filter { $0.rows.count == most }
      let pinned = [samples[index].topAnchor?.rowID, samples[index - 1].topAnchor?.rowID].compactMap { $0 }
      let step =
        pinned.lazy.compactMap { post in shared.first { $0.rows.contains(post) } }.first?.step ?? shared[0].step
      return abs(step - chain) <= FlingJudge.geometryNoise ? chain : step
    }
  }
#endif
