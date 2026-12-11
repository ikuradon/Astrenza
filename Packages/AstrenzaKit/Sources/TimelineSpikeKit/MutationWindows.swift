import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// The mutation-affected samples of a phase.
  ///
  /// A batch that changes layout (height change, insert, removal) is tagged on the sample of the UI update
  /// in which the store applied it. An implementation may present the geometry in a later commit, so the
  /// batch affects its tagged sample and the next `trailingSamples` presented samples (out-of-cycle commits
  /// included). A batch tagged before the phase affects the phase's leading samples the same way
  /// (`ProbePhaseRecord.commitsSinceChangeBeforeStart`).
  ///
  /// Interactions additionally cross-check the observed geometry: a row seen once in two consecutive samples
  /// whose height changed outside every window was not presented where its batch was tagged (or changed
  /// without a batch). Such a sample opens a window like a batch, and the interaction is inconclusive
  /// (`unattributedHeightChange`). The transition from the commit right before the touch-down
  /// (`ProbePhaseRecord.preTouchSample`) to sample 0 is cross-checked the same way. Every observed change is
  /// also recorded inside windows (`observedChanges`): a stall right after one is never excused
  /// (`FlingJudge`).
  ///
  /// Where an affected sample is one the evaluator cannot judge against an independent reference (the first
  /// touched sample, the lift, the fling onset, a hitch window or its exit, a handoff), the interaction is
  /// inconclusive (`ProbeFailureReason.mutationOverlaps`). Affected positions never seed or fit a model.
  struct MutationWindows {
    /// Presented samples after the tagged one that a batch may still present in.
    static let trailingSamples = 3
    /// Height difference of one row between two samples that counts as a change (pixel-aligned geometry).
    static let heightTolerance = 0.01

    /// `affected[i]`: sample `i` lies in a mutation window.
    private(set) var affected: [Bool]
    /// Samples at which an observed height change lay outside every window.
    private(set) var unattributed: [Int] = []
    /// Samples whose presented geometry changed against the previous sample (sample 0: against the pre-touch
    /// commit), inside or outside windows. Interactions only.
    private(set) var observedChanges: [Int] = []
    /// The sample right before the phase (pre-touch) lies in the window of a batch tagged before the phase.
    let beforeStartAffected: Bool

    init(record: ProbePhaseRecord, crossCheckGeometry: Bool) {
      let samples = record.samples
      affected = Array(repeating: false, count: samples.count)
      if let distance = record.commitsSinceChangeBeforeStart, distance >= 1 {
        // The batch's commit is `distance` commits before sample 0: it covers samples 0 ..< (window - distance).
        for index in 0..<max(0, min(samples.count, Self.trailingSamples + 1 - distance)) { affected[index] = true }
        beforeStartAffected = distance - 1 <= Self.trailingSamples
      } else {
        beforeStartAffected = false
      }
      for (index, sample) in samples.enumerated() where sample.isTaggedChange {
        open(at: index)
      }
      guard crossCheckGeometry, !samples.isEmpty else { return }
      let changed = samples.indices.map { index -> Bool in
        let previous = index == 0 ? record.preTouchSample : samples[index - 1]
        return previous.map { Self.observedHeightChange(from: $0, to: samples[index]) } ?? false
      }
      observedChanges = samples.indices.filter { changed[$0] }
      for index in samples.indices where changed[index] && !affected[index] {
        unattributed.append(index)
        open(at: index)
      }
    }

    private mutating func open(at index: Int) {
      for covered in index..<min(index + Self.trailingSamples + 1, affected.count) { affected[covered] = true }
    }

    subscript(index: Int) -> Bool { affected[index] }

    /// Whether any sample in `range` is affected.
    func any(in range: ClosedRange<Int>) -> Bool {
      let clamped = max(range.lowerBound, 0)...min(range.upperBound, affected.count - 1)
      guard clamped.lowerBound <= clamped.upperBound else { return false }
      return affected[clamped].contains(true)
    }

    /// A row seen exactly once in both samples changed height.
    static func observedHeightChange(from previous: ProbeSample, to sample: ProbeSample) -> Bool {
      sample.rows.contains { row in
        guard let now = sample.uniqueRow(row.rowID), let before = previous.uniqueRow(row.rowID) else { return false }
        return abs(now.height - before.height) > heightTolerance
      }
    }
  }
#endif
