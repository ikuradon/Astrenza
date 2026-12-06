import Foundation

/// Where the probe saw an anchor's marker on one sample, in window coordinates taken from presentation
/// layers. `minY == nil` means the marker was not found in the window (or only outside every clipping
/// ancestor, which is not on screen).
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

/// A row seen in one sample, besides the anchors: the bridge rows of anchor handoffs and the content of a
/// relaunch restore.
public struct RowObservation: Hashable, Sendable, Codable {
  public let rowID: TimelineRowID
  public let minY: Double
  public let height: Double
  /// The row's index in the store when the sample was taken (relative order only).
  public let order: Int?
  /// Some part of the row is inside the viewport after clipping by every clipping ancestor.
  public let visible: Bool

  public init(rowID: TimelineRowID, minY: Double, height: Double, order: Int?, visible: Bool) {
    self.rowID = rowID
    self.minY = minY
    self.height = height
    self.order = order
    self.visible = visible
  }
}

/// A row's index in the store at one sample (relative order only).
public struct RowOrder: Hashable, Sendable, Codable {
  public let rowID: TimelineRowID
  public let order: Int

  public init(rowID: TimelineRowID, order: Int) {
    self.rowID = rowID
    self.order = order
  }
}

/// One probe sample: what one Core Animation commit put on screen.
public struct ProbeSample: Hashable, Sendable, Codable {
  /// Model time of the UI update that committed (seconds, `CACurrentMediaTime` base).
  public var timestamp: Double
  /// The pinned top anchor. `nil` means the probe had no anchor at all (always a failure).
  public var topAnchor: AnchorObservation?
  /// The pinned secondary mid-viewport anchor, in phases that check it.
  public var secondaryAnchor: AnchorObservation?
  /// Scroll requested through the scripted-scroll contract since the previous sample, points
  /// (positive = content moves up).
  public var intendedScrollDelta: Double
  /// Finger y in window coordinates from the passive gesture observer (last known position).
  public var fingerY: Double?
  /// A height change or insert was applied in this frame (excluded from decay calibration).
  public var heightChangeApplied: Bool
  /// Index of the UI update (frame) the sample belongs to.
  public var frame: Int
  /// Taken by the backstop observer after a commit outside the UI update cycle (a second commit in the
  /// same frame). Judged like any other sample.
  public var outOfCycle: Bool
  /// The finger was down when the sample was taken.
  public var touching: Bool
  /// Every row the probe saw near the viewport, for anchor handoffs (bridges) and restore.
  public var rows: [RowObservation]
  /// Rows whose layout changed in this frame's batch (height changes, inserts, removals).
  public var changedRows: [TimelineRowID]
  /// Store order, at this sample, of the changed rows still in the store (height changes and inserts).
  public var changedOrders: [Int]
  /// Store order, at this sample, of every anchor pinned so far in the phase (on screen or not), so a
  /// bridge row can be proven rigid with an anchor that is not on screen.
  public var anchorOrders: [RowOrder]

  public init(
    timestamp: Double, topAnchor: AnchorObservation?, secondaryAnchor: AnchorObservation? = nil,
    intendedScrollDelta: Double = 0, fingerY: Double? = nil, heightChangeApplied: Bool = false, frame: Int? = nil,
    outOfCycle: Bool = false, touching: Bool = false, rows: [RowObservation] = [], changedRows: [TimelineRowID] = [],
    changedOrders: [Int] = [], anchorOrders: [RowOrder] = []
  ) {
    self.timestamp = timestamp
    self.topAnchor = topAnchor
    self.secondaryAnchor = secondaryAnchor
    self.intendedScrollDelta = intendedScrollDelta
    self.fingerY = fingerY
    self.heightChangeApplied = heightChangeApplied
    self.frame = frame ?? Int((timestamp * 1_000_000).rounded())
    self.outOfCycle = outOfCycle
    self.touching = touching
    self.rows = rows
    self.changedRows = changedRows
    self.changedOrders = changedOrders
    self.anchorOrders = anchorOrders
  }

  private enum CodingKeys: String, CodingKey {
    case timestamp, topAnchor, secondaryAnchor, intendedScrollDelta, fingerY, heightChangeApplied, frame, outOfCycle
    case touching, rows, changedRows, changedOrders, anchorOrders
  }

  /// Fields added after the first reports decode with their defaults, so older reports replay.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    timestamp = try container.decode(Double.self, forKey: .timestamp)
    topAnchor = try container.decodeIfPresent(AnchorObservation.self, forKey: .topAnchor)
    secondaryAnchor = try container.decodeIfPresent(AnchorObservation.self, forKey: .secondaryAnchor)
    intendedScrollDelta = try container.decodeIfPresent(Double.self, forKey: .intendedScrollDelta) ?? 0
    fingerY = try container.decodeIfPresent(Double.self, forKey: .fingerY)
    heightChangeApplied = try container.decodeIfPresent(Bool.self, forKey: .heightChangeApplied) ?? false
    frame = try container.decodeIfPresent(Int.self, forKey: .frame) ?? Int((timestamp * 1_000_000).rounded())
    outOfCycle = try container.decodeIfPresent(Bool.self, forKey: .outOfCycle) ?? false
    touching = try container.decodeIfPresent(Bool.self, forKey: .touching) ?? false
    rows = try container.decodeIfPresent([RowObservation].self, forKey: .rows) ?? []
    changedRows = try container.decodeIfPresent([TimelineRowID].self, forKey: .changedRows) ?? []
    changedOrders = try container.decodeIfPresent([Int].self, forKey: .changedOrders) ?? []
    anchorOrders = try container.decodeIfPresent([RowOrder].self, forKey: .anchorOrders) ?? []
  }

  /// Store order of `rowID` at this sample: from the anchor orders or the observed rows.
  public func order(of rowID: TimelineRowID) -> Int? {
    anchorOrders.first { $0.rowID == rowID }?.order ?? rows.first { $0.rowID == rowID }?.order
  }

  /// The single on-screen observation of `rowID` (`nil` when not on screen or shown more than once).
  public func uniqueRow(_ rowID: TimelineRowID) -> RowObservation? {
    let matches = rows.filter { $0.rowID == rowID }
    return matches.count == 1 ? matches[0] : nil
  }

  /// The observation of `rowID` in this sample: an anchor or one of the rows.
  public func observation(of rowID: TimelineRowID) -> RowObservation? {
    if let row = rows.first(where: { $0.rowID == rowID }) { return row }
    for anchor in [topAnchor, secondaryAnchor] {
      if let anchor, anchor.rowID == rowID, let minY = anchor.minY, anchor.height > 0 {
        return RowObservation(rowID: rowID, minY: minY, height: anchor.height, order: nil, visible: true)
      }
    }
    return nil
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

  /// Points a rect must overlap the viewport by to count as visible: absorbs floating-point noise of
  /// presentation geometry (a row edge at 115.99999999985 against a viewport edge at 116), far below the
  /// 1 pt threshold. The probe's anchor selection and the evaluator's validation both use `isVisible`.
  public static let visibilityTolerance = 0.01

  /// A rect is visible when it overlaps the viewport by more than `visibilityTolerance`.
  public func isVisible(minY rectMinY: Double, height: Double) -> Bool {
    rectMinY + height > minY + Self.visibilityTolerance && rectMinY < maxY - Self.visibilityTolerance
  }
}

/// The independent record of a real gesture, from the list's own pan gesture recognizer and the
/// passive finger observer (window coordinates, `CACurrentMediaTime` base).
public struct GestureRecord: Hashable, Sendable, Codable {
  /// Finger y at touch-down.
  public var touchDownFingerY: Double?
  /// Finger y when the list's pan gesture recognizer began (the content follows from here on).
  public var panBeganFingerY: Double?
  /// The list's pan gesture recognizer began: the gesture reached the list (independent of the content).
  public var panBegan = false
  /// UI update (`ProbeSample.frame`) in which the pan gesture recognizer began, and in which the finger lifted.
  public var panBeganFrame: Int?
  public var liftFrame: Int?
  /// Time and finger y of the lift.
  public var liftTime: Double?
  public var liftFingerY: Double?
  /// Pan velocity at the lift, points per second (window y).
  public var liftVelocity: Double?

  public init() {}
}

/// The samples of one measured phase plus what the evaluator needs to judge them.
public struct ProbePhaseRecord: Hashable, Sendable, Codable {
  public let stepIndex: Int
  public let kind: ProbePhaseKind
  public let checksSecondaryAnchor: Bool
  public let viewport: ProbeViewport
  /// UI updates (committed frames) while the phase was active.
  public let expectedFrames: Int
  /// UI updates the probe sampled after their commit. Every committed frame must be sampled.
  /// `nil` means one sample per frame (`samples.count`).
  public let coveredFrames: Int?
  public let samples: [ProbeSample]
  /// Relaunch restore only: the saved anchor's window y (ruler + saved offset).
  public let savedAnchorMinY: Double?
  /// Fling only: deceleration factor per millisecond. `nil` (the probe's default) calibrates it from the
  /// phase (`DecayCalibration`); tests may fix it.
  public let decayPerMillisecond: Double?
  /// Display frames in which the display link fired without a sampled commit after it (0 when the probe
  /// accounted for every frame).
  public var framesWithoutSample: Int
  /// Drag and fling: the gesture as the list's recognizer and the finger observer saw it.
  public var gesture: GestureRecord?
  /// Fling: index of the first sample taken after the lift (samples before it are finger-locked).
  public var liftIndex: Int?

  public init(
    stepIndex: Int, kind: ProbePhaseKind, checksSecondaryAnchor: Bool, viewport: ProbeViewport, expectedFrames: Int,
    coveredFrames: Int? = nil, samples: [ProbeSample], savedAnchorMinY: Double? = nil,
    decayPerMillisecond: Double? = nil, framesWithoutSample: Int = 0, gesture: GestureRecord? = nil,
    liftIndex: Int? = nil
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
    self.framesWithoutSample = framesWithoutSample
    self.gesture = gesture
    self.liftIndex = liftIndex
  }
}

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
  /// A height change landed on a sample that is not judged frame by frame (hitch window, motion onset).
  case heightChangeOnUnjudgedSample
  /// Fling: the deceleration could not be connected to the finger-locked motion before the lift.
  case unresolvedOnset
  /// Fling: the touches skipped a frame shortly before the lift (the finger stood still for a frame while
  /// touching, then caught up), so the scroll view's release velocity is not measured on the same
  /// motion the probe saw.
  case touchGapBeforeLift
  /// Drag or fling: the list's pan gesture recognizer never began (the gesture was not delivered).
  case gestureNotDelivered

  /// The phase could not be judged; it never passes and may be repeated.
  public var isInconclusive: Bool {
    switch self {
    case .handoffWithoutBridge, .unevaluableHitchWindow, .heightChangeOnUnjudgedSample, .unresolvedOnset,
      .touchGapBeforeLift, .gestureNotDelivered:
      true
    default: false
    }
  }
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
  /// Fling: widest envelope used for an excused sample, points (including the 2 x 1.0 pt widening).
  public var maxEnvelopeWidth = 0.0
  /// Samples at which the anchor was handed over to a new row, each judged through a bridge row.
  public var handoffs: [Int] = []
  /// Fling: the decay factor per millisecond the phase was judged with (calibrated from the phase).
  public var decayPerMillisecond: Double?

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
