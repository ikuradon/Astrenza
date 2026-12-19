import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Why a phase failed, or (`isInconclusive`) why it could not be judged. An inconclusive phase never
  /// counts as a pass.
  public enum ProbeFailureReason: Hashable, Sendable, Codable {
    case noSamples
    /// Committed frames the probe did not sample (`missing` of `expected`).
    case unsampledFrames(missing: Int, expected: Int)
    case missingAnchor
    case zeroSizedAnchor
    case anchorLeftViewport
    /// The pinned anchor id changed where re-picking is not allowed (outside scroll phases), or the old
    /// anchor was still observed inside the viewport.
    case illegalRepick
    /// During scroll, the anchor was observed outside the viewport while its predicted position was visible.
    case observedExitWhilePredictedVisible
    case deviationExceeded(points: Double)
    case missingFinger
    /// Real drag: the finger travelled `FingerLock.maximumSlop` or more while the content stayed still.
    case contentDidNotFollowFinger
    case momentumKilled
    /// Fling: the anchor moved against the direction of the deceleration.
    case motionReversed
    /// Fling: more than `FlingJudge.maximumExcusedFraction` of the samples fell in hitch windows, so the
    /// phase cannot be judged frame by frame.
    case tooManyExcusedSamples(excused: Int, judged: Int)
    case decelerationDidNotFinish
    /// Fling: a stall right after an observed presentation change was judged inside a hitch window. The
    /// judge never excuses such a stall; this guards that invariant.
    case postChangeStallExcused
    case missingDecayFactor
    case anchorNeverAppeared
    case restoreAppearedAtWrongPosition(points: Double)
    /// Restore: the first frame that presented timeline content did not show the saved row.
    case restoreShowedOtherContentFirst
    // Inconclusive: the phase could not be judged; never a pass.
    /// An anchor handoff without a row observed in both frames that is rigid with the old anchor.
    case handoffWithoutBridge
    /// A hitch window that cannot be judged (no valid motion estimate before it).
    case unevaluableHitchWindow
    /// A mutation-affected sample (`MutationWindows`) is one the evaluator cannot judge against an
    /// independent reference.
    case mutationOverlaps(MutationOverlap)
    /// Fling: a sample after a hitch or mutation window is off the trajectory but where the list could
    /// have come to a physical stop (stopping range, inside the envelope): ambiguous.
    case ambiguousStop
    /// Interaction: a row's height changed in a commit outside every mutation window (a batch presented
    /// later than its window, or a change without a batch): the attribution is unverified.
    case unattributedHeightChange
    /// Fling: the deceleration could not be connected to the finger-locked motion before the lift.
    case unresolvedOnset
    /// Fling: the touches skipped a frame two or three frames before the lift (the finger stood still for a
    /// frame while touching, then caught up; `FlingOnset.hasTouchGap`), so the scroll view's release
    /// velocity is not measured on the same motion the probe saw. The onset is not judged; the rest of the
    /// deceleration is (`FlingJudge`), and a failure there still fails the phase.
    case touchGapBeforeLift
    /// Drag or fling: the list's pan gesture recognizer never began (the gesture was not delivered).
    case gestureNotDelivered
    /// Restore: a sample showed the timeline before the list reported its ruler, so the saved offset has
    /// no contemporaneous reference.
    case restoreRulerUnknown
    /// Drag or fling: the content did not follow the finger because the list's pan gesture recognizer began
    /// `delayFrames` frames after the finger passed the pan hysteresis, with touches delivered, frames on time, no
    /// batch and no row movement before it, and the content following from then on (`LatePanBegin`).
    /// Otherwise that is `contentDidNotFollowFinger`. Capped at one per gate run by the strict checker.
    case latePanBegin(delayFrames: Int)
    /// Drag or fling: a sample showed a row more than once, so that row's position there cannot be attributed
    /// (`DeviationEvaluator.checkRowsSeenOnce`).
    case rowObservedTwice

    /// The phase could not be judged; it never passes and may be repeated.
    public var isInconclusive: Bool {
      switch self {
      case .handoffWithoutBridge, .unevaluableHitchWindow, .mutationOverlaps, .ambiguousStop, .unattributedHeightChange,
        .unresolvedOnset, .touchGapBeforeLift, .gestureNotDelivered, .restoreRulerUnknown, .latePanBegin,
        .rowObservedTwice:
        true
      default: false
      }
    }

    /// Inconclusive only because a hitch or stall window could not be judged (a late frame or a stall per
    /// `FlingJudge`, which the runner can cause): the interactions the harness may repeat beyond its usual
    /// attempts.
    public var isHitchWindowInconclusive: Bool {
      switch self {
      case .mutationOverlaps(.hitchWindow), .mutationOverlaps(.windowExit), .unevaluableHitchWindow: true
      default: false
      }
    }
  }

  /// Where a mutation-affected sample made an interaction unjudgeable.
  public enum MutationOverlap: String, Hashable, Sendable, Codable {
    /// The first touched sample (its baseline has no independent reference).
    case firstSample
    /// A static phase's baseline (first sample).
    case baseline
    /// The drag's lock frame while the two finger references disagree.
    case lockFrame
    /// The fling's lift sample.
    case liftSample
    /// The fling's onset window (origin through `FlingJudge.onsetSpan`), which seeds the model.
    case onset
    /// A hitch or stall window (excused sample).
    case hitchWindow
    /// The first on-time sample after a hitch or stall window.
    case windowExit
    /// An anchor handoff frame.
    case handoff
    /// A mid-fling mutation window without a valid motion estimate before it.
    case noVelocity
  }

  public struct ProbeFailure: Hashable, Sendable, Codable, CustomStringConvertible {
    public let seed: UInt64
    public let stepIndex: Int
    public let kind: ProbePhaseKind
    public let anchor: String
    public let sampleIndex: Int?
    public let timestamp: Double?
    public let reason: ProbeFailureReason

    public var description: String {
      let at = sampleIndex.map { " sample \($0) t=\(timestamp ?? 0)" } ?? ""
      let label = reason.isInconclusive ? " (inconclusive)" : ""
      return "seed \(seed) step \(stepIndex) [\(kind.rawValue)] \(anchor) anchor\(at): \(reason)\(label)"
    }
  }

  public enum ProbeVerdict: String, Hashable, Sendable, Codable {
    case passed
    case failed
    /// Could not be judged. Never counts as a pass.
    case inconclusive
  }

  public struct ProbePhaseResult: Hashable, Sendable, Codable {
    public let stepIndex: Int
    public let kind: ProbePhaseKind
    public let sampleCount: Int
    /// Frames covered by the probe (see `ProbePhaseRecord.coveredFrames`).
    public let coveredFrames: Int
    public let expectedFrames: Int
    /// Largest deviation over all frames (transients included), across all held anchors.
    public let maxDeviation: Double
    /// Definite failures.
    public let failures: [ProbeFailure]
    /// Reasons the phase could not be judged (empty when it was judged).
    public var inconclusive: [ProbeFailure] = []
    /// Fling: sample indices in hitch windows, judged against the envelope instead of frame by frame.
    public var excusedSamples: [Int] = []
    /// Fling: stalls (observed motion below 1/3 pt while more than 0.5 pt was predicted), each opening a
    /// hitch window like a late frame.
    public var stalledSamples: [Int] = []
    /// Fling: stalls in a post-change window (`postChangeSamples`), judged like any other sample (never
    /// excused).
    public var unexcusedStalls: [Int] = []
    /// Fling: samples in post-change windows (from the sample after an observed presentation change through
    /// at least the third after it and the first clean on-time sample), never excused and judged on the
    /// trajectory at their own timestamps.
    public var postChangeSamples: [Int] = []
    /// Interactions: samples whose presented row geometry changed against the previous sample (sample 0:
    /// against the commit before the touch-down), inside mutation windows or not.
    public var observedChanges: [Int] = []
    /// Fling: widest envelope used for an excused sample, points (including the 2 x 1.0 pt widening).
    public var maxEnvelopeWidth = 0.0
    /// Samples at which the anchor was handed over to a new row, each judged through a bridge row.
    public var handoffs: [Int] = []
    /// The handoffs at a batch that changed the old anchor's height, judged on the new anchor
    /// (`AnchorHandoff.batchSuccessor`).
    public var batchHandoffs: [Int] = []
    /// The handoffs the rule does not allow (`ProbeFailureReason.illegalRepick`).
    public var illegalHandoffs: [Int] = []
    /// Fling: the decay factor per millisecond the phase was judged with (calibrated from the phase).
    public var decayPerMillisecond: Double?
    /// Fling: the first deceleration sample's position against the fitted onset trajectory, in the fling's direction
    /// (negative: the first step fell short); `nil` when no onset was fitted or that sample is not in the fit.
    /// Recorded only; no rule reads it.
    public var onsetResidual: Double?

    public var verdict: ProbeVerdict {
      if !failures.isEmpty { return .failed }
      return inconclusive.isEmpty ? .passed : .inconclusive
    }

    public var passed: Bool { verdict == .passed }
  }

  public struct ProbeEvaluationReport: Hashable, Sendable, Codable {
    public let seed: UInt64
    public let phases: [ProbePhaseResult]

    public var passed: Bool { phases.allSatisfy(\.passed) }
    public var failures: [ProbeFailure] { phases.flatMap(\.failures) }

    /// One line per phase, every line naming the seed.
    public var summary: String {
      var lines = ["seed \(seed): \(passed ? "PASS" : "FAIL")"]
      for phase in phases {
        let maxText = String(format: "%.3f", phase.maxDeviation)
        lines.append(
          "seed \(seed) step \(phase.stepIndex) [\(phase.kind.rawValue)] max \(maxText) pt, "
            + "\(phase.coveredFrames)/\(phase.expectedFrames) frames (\(phase.sampleCount) samples), "
            + phase.verdict.rawValue)
        lines.append(contentsOf: (phase.failures + phase.inconclusive).prefix(5).map { "  \($0)" })
      }
      return lines.joined(separator: "\n")
    }
  }
#endif
