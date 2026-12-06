import QuartzCore
import TimelineSpikeKit
import UIKit

/// What the harness asks the probe to measure.
struct ProbePhaseSpec {
  let stepIndex: Int
  let kind: ProbePhaseKind
  let checksSecondaryAnchor: Bool
  /// Fixed for the whole run; the same ruler for every implementation.
  let viewport: TimelineViewport
  /// Relaunch restore: the anchor is the saved row, known up front. Otherwise it is picked on the
  /// phase's first sample with `AnchorPicker`.
  var pinnedTopID: TimelineRowID?
}

/// Per-phase facts the evaluator does not judge, kept for the report.
struct ProbePhaseDiagnostics: Codable, Sendable {
  /// Run-loop observer callbacks while the phase was active.
  var callbacks = 0
  /// Callbacks in the same frame whose observations were identical to the previous sample.
  var duplicateSamplesSkipped = 0
  /// Re-picks of the top anchor (scroll phases, predicted position left the viewport).
  var repicks = 0
  /// Largest |presentation - model| y of the top anchor marker. Non-zero means an animation was in
  /// flight (height changes must not animate).
  var maxPresentationModelGap = 0.0
  /// No row started in the lower half of the viewport, so the secondary anchor was not checked.
  var secondaryUnavailable = false
  /// Fling: the decay factor could not be calibrated from this phase and the nominal value was used.
  var decayIsNominal = false
  /// Fault injection: index of the first sample that saw the injected shift.
  var faultSampleIndex: Int?
}

/// Display-link based hitch estimate: time by which frames arrived later than the previous frame's
/// target, while `active`.
struct HitchEstimator: Sendable {
  var active = false
  private(set) var activeSeconds = 0.0
  private(set) var hitchSeconds = 0.0
  private(set) var frames = 0
  private var previousTimestamp: Double?
  private var previousDuration: Double?

  mutating func record(timestamp: Double, targetTimestamp: Double) {
    defer {
      previousTimestamp = timestamp
      previousDuration = targetTimestamp - timestamp
    }
    guard active, let previousTimestamp, let previousDuration, previousDuration > 0 else { return }
    let interval = timestamp - previousTimestamp
    activeSeconds += interval
    frames += 1
    let late = interval - previousDuration
    if late > previousDuration * 0.5 { hitchSeconds += late }
  }

  mutating func reset() {
    activeSeconds = 0
    hitchSeconds = 0
    frames = 0
  }

  /// Hitch time ratio, milliseconds of hitch per second of measured time.
  var millisecondsPerSecond: Double { activeSeconds > 0 ? hitchSeconds * 1_000 / activeSeconds : 0 }
}

struct ActivePhase {
  let spec: ProbePhaseSpec
  let startFrame: Int
  var expectedFrames = 0
  var coveredFrames = 0
  var lastCoveredFrame = -1
  var lastSampleFrame = -1
  var samples: [ProbeSample] = []
  var topID: TimelineRowID?
  var secondaryID: TimelineRowID?
  var lastTopY: Double?
  var lastTopID: TimelineRowID?
  var lastSecondaryY: Double?
  var predictor = ScrollPredictor()
  var diagnostics = ProbePhaseDiagnostics()

  init(spec: ProbePhaseSpec, startFrame: Int) {
    self.spec = spec
    self.startFrame = startFrame
    self.topID = spec.pinnedTopID
  }
}

/// Mirrors `DeviationEvaluator`'s prediction of the top anchor in scroll phases, so the probe re-picks
/// only when the evaluator would allow it. Fling uses the nominal decay (the evaluator uses the
/// calibrated one); the re-pick margin covers the difference.
struct ScrollPredictor {
  var height = 0.0
  // Scripted scroll.
  var predictedY: Double?
  // Drag.
  var firstFinger: Double?
  var lockOffset: Double?
  // Fling.
  var previousY: Double?
  var previousTime: Double?
  var previousDisplacement: Double?
  var kind: ProbePhaseKind?

  func predict(timestamp: Double, intended: Double, fingerY: Double?) -> Double? {
    switch kind {
    case .scriptedScroll:
      return predictedY.map { $0 - intended }
    case .drag:
      guard let fingerY, let lockOffset else { return nil }
      return fingerY + lockOffset
    case .fling:
      guard let previousY, let previousTime, let previousDisplacement else { return nil }
      return previousY + previousDisplacement * pow(DecayCalibration.nominal, (timestamp - previousTime) * 1_000)
    default:
      return nil
    }
  }

  mutating func repick(timestamp: Double) {
    switch kind {
    case .scriptedScroll:
      predictedY = nil
    case .drag:
      lockOffset = nil
    case .fling:
      if let previousTime, let displacement = previousDisplacement {
        previousDisplacement = displacement * pow(DecayCalibration.nominal, (timestamp - previousTime) * 1_000)
      }
      previousY = nil
    default:
      break
    }
  }

  mutating func update(
    observation: AnchorObservation?, kind: ProbePhaseKind, timestamp: Double, intended: Double, fingerY: Double?
  ) {
    self.kind = kind
    if kind == .scriptedScroll { predictedY = predictedY.map { $0 - intended } }
    guard let observation, let minY = observation.minY, observation.height > 0 else { return }
    height = observation.height
    switch kind {
    case .scriptedScroll:
      if predictedY == nil { predictedY = minY }
    case .drag:
      updateFingerLock(minY: minY, fingerY: fingerY)
    case .fling:
      if let previousY { previousDisplacement = minY - previousY }
      previousY = minY
      previousTime = timestamp
    default:
      break
    }
  }

  /// Drag: the lock offset is taken after the first finger move (touch slop), like the evaluator.
  private mutating func updateFingerLock(minY: Double, fingerY: Double?) {
    guard let fingerY else { return }
    if firstFinger == nil { firstFinger = fingerY }
    if lockOffset == nil && fingerY != firstFinger { lockOffset = minY - fingerY }
  }
}

/// `CADisplayLink` needs an Objective-C target; this one forwards to a closure.
@MainActor
final class ProbeDisplayLinkTarget: NSObject {
  private let handler: @MainActor (CADisplayLink) -> Void

  init(handler: @escaping @MainActor (CADisplayLink) -> Void) {
    self.handler = handler
  }

  @objc func step(_ link: CADisplayLink) {
    handler(link)
  }
}
