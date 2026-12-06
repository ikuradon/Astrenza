import Foundation

/// Where the probe saw an anchor's marker on one sample, in window coordinates taken from presentation
/// layers. `minY == nil` means the marker was not found in the window.
public struct AnchorObservation: Hashable, Sendable, Codable {
  public let rowID: TimelineRowID
  public let minY: Double?
  public let height: Double

  public init(rowID: TimelineRowID, minY: Double?, height: Double) {
    self.rowID = rowID
    self.minY = minY
    self.height = height
  }

  public static func missing(_ rowID: TimelineRowID) -> AnchorObservation {
    AnchorObservation(rowID: rowID, minY: nil, height: 0)
  }
}

/// One authoritative probe sample (one Core Animation commit).
public struct ProbeSample: Hashable, Sendable, Codable {
  /// Display-link timestamp, seconds.
  public let timestamp: Double
  /// The pinned top anchor. `nil` means the probe had no anchor at all (always a failure).
  public let topAnchor: AnchorObservation?
  /// The pinned secondary mid-viewport anchor, in phases that check it.
  public let secondaryAnchor: AnchorObservation?
  /// Scroll the harness applied since the previous sample, points (positive = content moves up).
  public let intendedScrollDelta: Double
  /// Finger y in window coordinates from the passive gesture observer, during real drags.
  public let fingerY: Double?
  /// A height change or insert was applied in this frame (excluded from decay calibration).
  public let heightChangeApplied: Bool

  public init(
    timestamp: Double, topAnchor: AnchorObservation?, secondaryAnchor: AnchorObservation? = nil,
    intendedScrollDelta: Double = 0, fingerY: Double? = nil, heightChangeApplied: Bool = false
  ) {
    self.timestamp = timestamp
    self.topAnchor = topAnchor
    self.secondaryAnchor = secondaryAnchor
    self.intendedScrollDelta = intendedScrollDelta
    self.fingerY = fingerY
    self.heightChangeApplied = heightChangeApplied
  }
}

/// Visible region of the list in window coordinates (same for all implementations).
public struct ProbeViewport: Hashable, Sendable, Codable {
  public let minY: Double
  public let maxY: Double

  public init(minY: Double, maxY: Double) {
    self.minY = minY
    self.maxY = maxY
  }

  /// A rect is visible when any part of it overlaps the viewport.
  public func isVisible(minY rectMinY: Double, height: Double) -> Bool {
    rectMinY + height > minY && rectMinY < maxY
  }
}

/// The samples of one measured phase plus what the evaluator needs to judge them.
public struct ProbePhaseRecord: Hashable, Sendable, Codable {
  public let stepIndex: Int
  public let kind: ProbePhaseKind
  public let checksSecondaryAnchor: Bool
  public let viewport: ProbeViewport
  /// Frames the display link expected during the phase. Fewer than 90 % covered frames fails the phase.
  public let expectedFrames: Int
  /// Display-link frames in which the probe's run-loop observer ran at least once. The probe can take
  /// more than one sample per frame (one per Core Animation commit), so coverage is counted per frame.
  /// `nil` means one sample per frame (`samples.count`).
  public let coveredFrames: Int?
  public let samples: [ProbeSample]
  /// Relaunch restore only: the saved anchor's window y (ruler + saved offset).
  public let savedAnchorMinY: Double?
  /// Fling only: deceleration factor per millisecond, calibrated per run (nominal 0.998).
  public let decayPerMillisecond: Double?

  public init(
    stepIndex: Int, kind: ProbePhaseKind, checksSecondaryAnchor: Bool, viewport: ProbeViewport, expectedFrames: Int,
    coveredFrames: Int? = nil, samples: [ProbeSample], savedAnchorMinY: Double? = nil,
    decayPerMillisecond: Double? = nil
  ) {
    self.stepIndex = stepIndex
    self.kind = kind
    self.checksSecondaryAnchor = checksSecondaryAnchor
    self.viewport = viewport
    self.expectedFrames = expectedFrames
    self.coveredFrames = coveredFrames
    self.samples = samples
    self.savedAnchorMinY = savedAnchorMinY
    self.decayPerMillisecond = decayPerMillisecond
  }
}

/// Why a phase failed.
public enum ProbeFailureReason: Hashable, Sendable, Codable {
  case noSamples
  case insufficientSamples(observed: Int, expected: Int)
  case missingAnchor
  case zeroSizedAnchor
  case anchorLeftViewport
  /// The pinned anchor id changed where re-picking is not allowed (outside scroll phases, or while
  /// its predicted position was still visible).
  case illegalRepick
  /// During scroll, the anchor was observed outside the viewport while its predicted position was visible.
  case observedExitWhilePredictedVisible
  case deviationExceeded(points: Double)
  case missingFinger
  /// Real drag: the finger travelled past `FingerLock.maximumSlop` while the anchor stayed still.
  case contentDidNotFollowFinger
  case momentumKilled
  /// Fling: the anchor moved against the direction of the deceleration.
  case motionReversed
  /// Fling: more than `FlingJudge.maximumExcusedFraction` of the samples fell in hitch windows, so the
  /// phase cannot be judged frame by frame.
  case tooManyExcusedSamples(excused: Int, judged: Int)
  case decelerationDidNotFinish
  case missingDecayFactor
  case anchorNeverAppeared
  case restoreAppearedAtWrongPosition(points: Double)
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
    return "seed \(seed) step \(stepIndex) [\(kind.rawValue)] \(anchor) anchor\(at): \(reason)"
  }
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
  public let failures: [ProbeFailure]
  /// Fling: sample indices in hitch windows, judged against the envelope instead of frame by frame.
  public var excusedSamples: [Int] = []
  /// Fling: widest envelope used for an excused sample, points (including the 2 x 1.0 pt widening).
  public var maxEnvelopeWidth = 0.0

  public var passed: Bool { failures.isEmpty }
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
          + (phase.passed ? "pass" : "FAIL"))
      lines.append(contentsOf: phase.failures.prefix(5).map { "  \($0)" })
    }
    return lines.joined(separator: "\n")
  }
}
