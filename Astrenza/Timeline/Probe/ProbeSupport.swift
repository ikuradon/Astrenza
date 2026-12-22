import QuartzCore
import TimelineSources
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
  /// The list's area between its insets now, read from the list itself: recorded in every sample of the phase as its
  /// ruler and viewport. `nil`: the phase records none.
  var listArea: (@MainActor () -> TimelineViewport?)?
}

/// Per-phase facts the evaluator does not judge, kept for the report.
struct ProbePhaseDiagnostics: Codable, Sendable {
  /// Samples taken (post-commit and backstop) while the phase was active.
  var callbacks = 0
  /// Samples taken after a commit outside the UI update cycle.
  var outOfCycleSamples = 0
  /// Handoffs of the top anchor (scroll phases, the pinned row was observed outside the viewport).
  var repicks = 0
  /// Largest |presentation - model| y of the top anchor marker. Non-zero means an animation was in
  /// flight (height changes must not animate).
  var maxPresentationModelGap = 0.0
  /// The phase required a secondary anchor and no row qualified (the phase cannot pass).
  var secondaryUnavailable = false
  /// Fault injection: index of the first sample that saw the injected shift.
  var faultSampleIndex: Int?
  /// Longest interval between display-link callbacks during the phase, seconds (main-thread stalls).
  var longestFrameInterval = 0.0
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
  /// UI updates (post-commit callbacks) while the phase was active, and those sampled.
  var expectedFrames = 0
  var coveredFrames = 0
  /// Display-link callbacks while the phase was active, and those without a sampled commit after them.
  var displayFrames = 0
  var framesWithoutSample = 0
  var samples: [ProbeSample] = []
  var topID: TimelineRowID?
  /// Every top anchor pinned in the phase, oldest first (their store order goes into each sample).
  var pinnedIDs: [TimelineRowID] = []
  var secondaryID: TimelineRowID?
  var lastTopY: Double?
  var lastTopID: TimelineRowID?
  var lastSecondaryY: Double?
  /// Motion of the pinned top anchor in the latest sample (same row in both), and its height.
  var lastTopMotion: Double?
  var lastTopHeight: Double?
  /// Commits between the latest layout change before the phase and its first sample.
  var commitsSinceChangeBeforeStart: Int?
  /// Rows presented by the idle commit right before a touched phase's first sample.
  var preTouchSample: ProbeSample?
  /// The UI update of the last store batch (any) applied before the phase's first sample.
  var lastBatchFrameBeforeStart: Int?
  /// The pinned anchor was observed outside the viewport; the next sample hands it over.
  var handoffPending = false
  var gesture: GestureRecord?
  /// Drag and fling: the latest UI update the probe had a display-link callback in, and whether the list was
  /// decelerating at its first callback in that update (`GestureRecord.listAtLiftUpdate`).
  var firstCallback: (update: Int, decelerating: Bool)?
  var diagnostics = ProbePhaseDiagnostics()
  /// Drag and fling: the first sample in which the content followed the finger after the pan began (the
  /// evaluator's lock frame: moved more than `FingerLock` still tolerance from the first sample).
  var contentFollowedAtSample: Int?

  init(spec: ProbePhaseSpec, startFrame: Int) {
    self.spec = spec
    self.startFrame = startFrame
    self.topID = spec.pinnedTopID
    self.pinnedIDs = spec.pinnedTopID.map { [$0] } ?? []
  }
}

/// Changes applied in the frame being built, tagged on the sample of its commit.
struct PendingChanges {
  var intendedDelta = 0.0
  var layoutChanged = false
  var rows: [TimelineRowID] = []
  var requests: [Int] = []
  /// Any store batch was applied in this frame (content-only ones included).
  var batchApplied = false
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
