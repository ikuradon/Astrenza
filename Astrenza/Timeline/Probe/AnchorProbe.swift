import QuartzCore
import TimelineSources
import TimelineSpikeKit
import UIKit

/// The in-process anchor probe (plan 4.5 d). Binding semantics:
/// - Every UI update is sampled right after its Core Animation commit, from a `UIUpdateLink` action in
///   `UIUpdateActionPhase.afterCATransactionCommit`. UIKit documents that layer changes made from that
///   phase on go on screen only with the next UI update, so each sample sees exactly what its update
///   committed. Commits outside the UI update cycle (`CATransaction.flush()`) are caught by a backstop
///   run-loop observer and sampled too (`ProbeSample.outOfCycle`). A display frame without a sampled
///   commit is counted (`ProbePhaseRecord.framesWithoutSample`) and fails the phase.
/// - Geometry comes from presentation layers (`ProbeGeometry`), clipped by the clipping ancestors,
///   never from `contentOffset`.
/// - The top anchor is pinned for the whole phase. In scroll phases it is handed over when the pinned
///   row was observed entirely outside the viewport (or no longer on screen): the new top anchor is picked
///   at the next sample. Every sample also records the rows on screen, so the evaluator judges the
///   handoff frame through a bridge row seen in both frames. At the sample that presents a batch changing
///   the pinned row's height, the row R6 named in the sample before is pinned instead, the row the container
///   kept in place (`AnchorHandoff.batchSuccessor`); the evaluator judges that frame on the new row.
/// - Attribution: a batch is tagged on the sample of the commit that follows its apply (the UI update it
///   was applied in), in or out of a phase, post-commit or backstop. The commits since the last tagged
///   batch before a phase go into the record (`ProbePhaseRecord.commitsSinceChangeBeforeStart`), so a
///   batch presented in the phase's first commits is covered by its mutation window.
/// - A phase ends at the next display frame after `endPhase` is called, so the interval after its last
///   sample is checked for a frame without a sampled commit too.
@MainActor
final class AnchorProbe {
  /// Displacement per frame below which the anchor counts as not moving.
  static let motionThreshold = 0.05

  let finger = FingerObserver()
  private(set) weak var window: UIWindow?
  private var backstopObserver: CFRunLoopObserver?
  private var displayLink: CADisplayLink?
  private var displayLinkTarget: ProbeDisplayLinkTarget?
  private var updateLink: UIUpdateLink?
  private let orderCheck = UpdateOrderCheck()
  private let gestureRecorder = PanGestureRecorder()
  /// The list whose pan the recorder observes (its deceleration state goes into the gesture record).
  private(set) weak var observedList: UIScrollView?

  /// Display-link frames since attach.
  private(set) var frameIndex = 0
  private(set) var frameTimestamp = 0.0
  /// Post-commit UI updates since attach, and the model time of the latest one.
  private(set) var updateIndex = 0
  private(set) var updateTimestamp = 0.0
  private var updateSinceDisplayLink = true
  var orderReport: ObserverOrderReport { orderCheck.report }
  var hitch = HitchEstimator()

  /// Store order of a row (relative order only), recorded with every row observation.
  var rowOrder: (TimelineRowID) -> Int? = { _ in nil }
  /// The list's ruler and visible region right now (relaunch restore samples record it).
  var listViewport: (() -> TimelineViewport?)?
  /// Displacement from the first sample above which the content follows the finger (the evaluator's
  /// still tolerance before the lock frame).
  static let contentFollowTolerance = 0.01
  /// Drag and fling: the content followed the finger after the pan began (the lock frame has passed).
  var contentFollowed: Bool { phase?.contentFollowedAtSample != nil }
  /// Called on every display-link frame, before that frame's commit (harness actions, faults).
  var onFrame: ((CADisplayLink) -> Void)?
  /// Called once right after the next sample of an active phase, then cleared (fault injection).
  var afterNextSample: (() -> Void)?
  /// Set by the fault injector in the frame it shifts the list; the next sample records its index.
  var faultArmed = false
  /// Called once when the active phase closes, in the display frame that ends it, after its last sample and
  /// before `endPhase` returns (the harness takes the phase's hold evidence here).
  var onPhaseClosed: (() -> Void)?

  /// The active phase (internal for the sampling extension, `AnchorProbe+Sampling`).
  var phase: ActivePhase?
  /// Changes of the frame being built, tagged on its sample (readable by tests).
  private(set) var pending = PendingChanges()
  /// Commits seen since attach (post-commit and backstop), and the one the latest layout change was
  /// tagged on.
  private(set) var commitCount = 0
  private var lastChangeCommit: Int?
  /// UI update of the latest commit that presented a store batch (any batch).
  private(set) var lastBatchFrame: Int?
  /// Rows observed at idle commits while `capturesIdleRows` (the reference of the first touched sample).
  var capturesIdleRows = false
  private var lastIdle: (commit: Int, sample: ProbeSample)?
  private var closing: CheckedContinuation<Void, Never>?
  private var closedPhase: ActivePhase?
  /// Timestamp of the last frame in which the pinned top anchor moved.
  var lastMotionTimestamp = 0.0

  var isAttached: Bool { window != nil }
  var isPhaseActive: Bool { phase != nil }
  /// The pinned top anchor of the active phase (`nil` before the first sample picks it).
  var pinnedTopID: TimelineRowID? { phase?.topID }
  var activeSampleCount: Int { phase?.samples.count ?? 0 }
  /// The pinned anchor was observed outside the viewport: the frame being built now is a handoff frame.
  var handoffPending: Bool { phase?.handoffPending ?? false }
  /// Gesture record of the active phase (drag, fling).
  var gesture: GestureRecord? { phase?.gesture }

  // MARK: Lifecycle

  func attach(to window: UIWindow) {
    guard self.window == nil else { return }
    self.window = window
    window.addGestureRecognizer(finger)
    finger.onTouchDown = { [weak self] y in self?.phase?.gesture?.touchDownFingerY = Double(y) }
    // Touch and gesture handlers run inside a UI update (event dispatch phase), so the update in progress
    // is `updateIndex + 1`.
    finger.onLift = { [weak self] y, time in
      guard let self, self.phase?.gesture?.liftFrame == nil else { return }
      self.phase?.gesture?.liftFingerY = Double(y)
      self.phase?.gesture?.liftTime = time
      self.phase?.gesture?.liftFrame = self.updateIndex + 1
    }
    gestureRecorder.onBegan = { [weak self] y in
      guard let self, self.phase?.gesture?.panBegan == false else { return }
      self.phase?.gesture?.panBegan = true
      self.phase?.gesture?.panBeganFingerY = Double(y)
      self.phase?.gesture?.panBeganFrame = self.updateIndex + 1
    }
    gestureRecorder.onEnded = { [weak self] velocity, time in self?.panEnded(velocity: velocity, time: time) }

    orderCheck.install(on: window)
    let link = UIUpdateLink(view: window)
    link.addAction(to: .afterCATransactionCommit) { [weak self] _, info in
      self?.postCommit(modelTime: info.modelTime)
    }
    link.requiresContinuousUpdates = true
    link.isEnabled = true
    updateLink = link

    // Every run-loop iteration, between UI updates: catches commits outside the update cycle.
    let activities =
      CFRunLoopActivity.beforeTimers.rawValue | CFRunLoopActivity.beforeSources.rawValue
      | CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let backstop = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, activities, true, ProbeRunLoopOrder.backstop)
    {
      [weak self] _, _ in
      MainActor.assumeIsolated { self?.backstopFired() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), backstop, .commonModes)
    backstopObserver = backstop

    let target = ProbeDisplayLinkTarget { [weak self] link in self?.frameFired(link) }
    let displayLink = CADisplayLink(target: target, selector: #selector(ProbeDisplayLinkTarget.step(_:)))
    displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    displayLink.add(to: .main, forMode: .common)
    self.displayLink = displayLink
    displayLinkTarget = target
  }

  func detach() {
    displayLink?.invalidate()
    displayLink = nil
    displayLinkTarget = nil
    updateLink?.isEnabled = false
    updateLink = nil
    if let backstopObserver { CFRunLoopObserverInvalidate(backstopObserver) }
    backstopObserver = nil
    orderCheck.remove()
    gestureRecorder.detach()
    observedList = nil
    window?.removeGestureRecognizer(finger)
    window = nil
  }

  // MARK: Inputs from the harness

  /// Scroll requested through the scripted-scroll contract in this frame's batch (points, positive =
  /// content moves up); goes into the next sample.
  func addIntendedScrollDelta(_ delta: Double) {
    pending.intendedDelta += delta
  }

  /// A batch that changes layout was applied in this frame.
  func noteLayoutChange(rows: [TimelineRowID]) {
    pending.layoutChanged = true
    pending.rows.append(contentsOf: rows)
  }

  /// A store batch, any batch (content-only resolves included), was applied in this frame, with its tagged
  /// mutation requests (`TimelineApplyBatch.requestIDs`). Called once for every applied batch.
  func noteBatchApplied(requests ids: [Int]) {
    pending.batchApplied = true
    pending.requests.append(contentsOf: ids)
  }

  /// Commits since the latest layout change was tagged (`nil` when none since attach).
  var commitsSinceLayoutChange: Int? { lastChangeCommit.map { commitCount - $0 } }

  /// Points the pinned top anchor moved in the latest sample (0 before two samples of the same row).
  var anchorSpeed: Double { abs(phase?.lastTopMotion ?? 0) }

  /// The pinned top anchor is pending a handoff, or moving at its current speed (with 50% slack) it
  /// leaves the viewport by the handoff margin within `count` samples.
  func handoffExpected(withinSamples count: Int) -> Bool {
    guard let phase else { return false }
    if phase.handoffPending { return true }
    guard let y = phase.lastTopY, let height = phase.lastTopHeight, let motion = phase.lastTopMotion,
      abs(motion) > 0.01
    else { return false }
    let viewport = phase.spec.viewport.probeViewport
    let distance =
      motion < 0 ? (y + height) - (viewport.minY - AnchorHandoff.margin) : (viewport.maxY + AnchorHandoff.margin) - y
    return distance <= abs(motion) * 1.5 * Double(count)
  }

  /// Observe the list's own pan gesture recognizer during drags and flings (independent gesture record).
  func observeGestures(of scrollView: UIScrollView?) {
    gestureRecorder.attach(to: scrollView?.panGestureRecognizer, window: window)
    observedList = scrollView
  }

  // MARK: Phases

  /// Starts a phase. Changes applied in the frame being built stay pending: they are tagged on the
  /// phase's first sample (and earlier ones count through `commitsSinceChangeBeforeStart`).
  func beginPhase(_ spec: ProbePhaseSpec) {
    lastMotionTimestamp = frameTimestamp
    phase = ActivePhase(spec: spec, startFrame: updateIndex)
    if let lastIdle, lastIdle.commit == commitCount, capturesIdleRows {
      phase?.preTouchSample = lastIdle.sample
    }
    if spec.kind == .drag || spec.kind == .fling {
      var gesture = GestureRecord()
      if finger.isTouching { gesture.touchDownFingerY = finger.touchDownY.map(Double.init) }
      phase?.gesture = gesture
    }
  }

  /// Ends the active phase at the next display frame (which checks the interval after the last sample for
  /// a frame without a sampled commit) and returns what the evaluator needs. `savedAnchorMinY` and
  /// `savedAnchorOffset` are for relaunch restore.
  func endPhase(savedAnchorMinY: Double? = nil, savedAnchorOffset: Double? = nil) async -> (
    record: ProbePhaseRecord, diagnostics: ProbePhaseDiagnostics
  )? {
    guard self.phase != nil, closing == nil else { return nil }
    await withCheckedContinuation { closing = $0 }
    guard var phase = closedPhase else { return nil }
    closedPhase = nil
    var liftIndex: Int?
    if phase.spec.kind == .fling, let liftFrame = phase.gesture?.liftFrame {
      // The decay factor is calibrated by the evaluator from the phase's chain.
      liftIndex = phase.samples.firstIndex { $0.frame >= liftFrame }
    }
    var record = ProbePhaseRecord(
      stepIndex: phase.spec.stepIndex, kind: phase.spec.kind, checksSecondaryAnchor: phase.spec.checksSecondaryAnchor,
      viewport: phase.spec.viewport.probeViewport, expectedFrames: phase.expectedFrames,
      coveredFrames: phase.coveredFrames, samples: phase.samples, savedAnchorMinY: savedAnchorMinY,
      framesWithoutSample: phase.framesWithoutSample, gesture: phase.gesture,
      liftIndex: liftIndex, commitsSinceChangeBeforeStart: phase.commitsSinceChangeBeforeStart,
      preTouchSample: phase.preTouchSample)
    record.savedAnchorOffset = savedAnchorOffset
    record.lastBatchFrameBeforeStart = phase.lastBatchFrameBeforeStart
    if phase.spec.checksSecondaryAnchor && phase.secondaryID == nil {
      // Required but not found: recorded as missing, so the phase cannot pass.
      phase.diagnostics.secondaryUnavailable = true
      record = record.withMissingSecondary()
    }
    return (record, phase.diagnostics)
  }

  // MARK: Display link and UI updates

  private func frameFired(_ link: CADisplayLink) {
    noteFirstCallback()
    frameIndex += 1
    if !updateSinceDisplayLink {
      orderCheck.noteDisplayFrameWithoutUpdate()
      if phase != nil && phase?.displayFrames ?? 0 > 0 { phase?.framesWithoutSample += 1 }
    }
    updateSinceDisplayLink = false
    if let longest = phase?.diagnostics.longestFrameInterval {
      phase?.diagnostics.longestFrameInterval = max(longest, link.timestamp - frameTimestamp)
    }
    frameTimestamp = link.timestamp
    hitch.record(timestamp: link.timestamp, targetTimestamp: link.targetTimestamp)
    phase?.displayFrames += 1
    if let closing {
      // The interval after the phase's last sample is checked: the phase ends here.
      closedPhase = phase
      phase = nil
      self.closing = nil
      onPhaseClosed?()
      closing.resume()
    }
    orderCheck.frameFired()
    onFrame?(link)
  }

  private func postCommit(modelTime: Double) {
    updateIndex += 1
    updateTimestamp = modelTime
    noteLiftUpdate()
    updateSinceDisplayLink = true
    orderCheck.postCommit(scrolling: phase?.spec.kind.allowsRepick ?? false)
    commitCount += 1
    if phase != nil, let window {
      phase?.expectedFrames += 1
      takeSample(in: window, outOfCycle: false)
      phase?.coveredFrames += 1
    } else {
      idleCommit(outOfCycle: false)
    }
    orderCheck.sampleWasTaken()
    if phase != nil, let action = afterNextSample {
      afterNextSample = nil
      action()
    }
  }

  /// Between UI updates: a commit outside the update cycle is sampled as well.
  private func backstopFired() {
    guard orderCheck.checkOutOfCycleCommit() else { return }
    commitCount += 1
    if phase != nil, let window {
      phase?.diagnostics.outOfCycleSamples += 1
      takeSample(in: window, outOfCycle: true)
    } else {
      idleCommit(outOfCycle: true)
    }
    orderCheck.sampleWasTaken()
  }

  /// A commit outside every phase: its batch is tagged (attribution for the next phase), and while
  /// `capturesIdleRows` the rows it presented are kept as the reference of a first touched sample.
  private func idleCommit(outOfCycle: Bool) {
    let changes = consumePending()
    guard capturesIdleRows, let window, let viewport = idleViewport else {
      lastIdle = nil
      return
    }
    lastIdle = (
      commitCount,
      ProbeSample(
        timestamp: updateTimestamp, topAnchor: nil, frame: updateIndex, outOfCycle: outOfCycle,
        rows: ProbeGeometry.rowObservations(in: window, viewport: viewport, order: rowOrder),
        changedRows: changes.rows, batchApplied: changes.batchApplied)
    )
  }

  /// Viewport of the idle row capture.
  var idleViewport: TimelineViewport?

  /// Takes the changes of the commit just made and tags it when one changed layout.
  func consumePending() -> PendingChanges {
    let changes = pending
    pending = PendingChanges()
    if changes.layoutChanged { lastChangeCommit = commitCount }
    if changes.batchApplied { lastBatchFrame = updateIndex }
    return changes
  }
}
