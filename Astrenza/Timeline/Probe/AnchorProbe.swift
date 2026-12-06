import QuartzCore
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
///   handoff frame through a bridge row seen in both frames.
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
  /// Called on every display-link frame, before that frame's commit (harness actions, faults).
  var onFrame: ((CADisplayLink) -> Void)?
  /// Called once right after the next sample of an active phase, then cleared (fault injection).
  var afterNextSample: (() -> Void)?
  /// Set by the fault injector in the frame it shifts the list; the next sample records its index.
  var faultArmed = false

  private var phase: ActivePhase?
  private var pendingIntendedDelta = 0.0
  private var pendingLayoutChange = false
  private var pendingChangedRows: [TimelineRowID] = []
  /// Timestamp of the last frame in which the pinned top anchor moved.
  private(set) var lastMotionTimestamp = 0.0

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
    gestureRecorder.onEnded = { [weak self] velocity in self?.phase?.gesture?.liftVelocity = Double(velocity) }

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
    window?.removeGestureRecognizer(finger)
    window = nil
  }

  // MARK: Inputs from the harness

  /// Scroll requested through the scripted-scroll contract in this frame's batch (points, positive =
  /// content moves up); goes into the next sample.
  func addIntendedScrollDelta(_ delta: Double) {
    pendingIntendedDelta += delta
  }

  /// A batch that changes layout was applied in this frame.
  func noteLayoutChange(rows: [TimelineRowID]) {
    pendingLayoutChange = true
    pendingChangedRows.append(contentsOf: rows)
  }

  /// Observe the list's own pan gesture recognizer during drags and flings (independent gesture record).
  func observeGestures(of scrollView: UIScrollView?) {
    gestureRecorder.attach(to: scrollView?.panGestureRecognizer, window: window)
  }

  // MARK: Phases

  func beginPhase(_ spec: ProbePhaseSpec) {
    pendingIntendedDelta = 0
    pendingLayoutChange = false
    pendingChangedRows = []
    lastMotionTimestamp = frameTimestamp
    phase = ActivePhase(spec: spec, startFrame: updateIndex)
    if spec.kind == .drag || spec.kind == .fling {
      var gesture = GestureRecord()
      if finger.isTouching { gesture.touchDownFingerY = finger.touchDownY.map(Double.init) }
      phase?.gesture = gesture
    }
  }

  /// Ends the active phase and returns what the evaluator needs. `savedAnchorMinY` is for relaunch restore.
  func endPhase(savedAnchorMinY: Double? = nil) -> (record: ProbePhaseRecord, diagnostics: ProbePhaseDiagnostics)? {
    guard var phase else { return nil }
    self.phase = nil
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
      liftIndex: liftIndex)
    if phase.spec.checksSecondaryAnchor && phase.secondaryID == nil {
      // Required but not found: recorded as missing, so the phase cannot pass.
      phase.diagnostics.secondaryUnavailable = true
      record = record.withMissingSecondary()
    }
    return (record, phase.diagnostics)
  }

  // MARK: Display link and UI updates

  private func frameFired(_ link: CADisplayLink) {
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
    orderCheck.frameFired()
    onFrame?(link)
  }

  private func postCommit(modelTime: Double) {
    updateIndex += 1
    updateTimestamp = modelTime
    updateSinceDisplayLink = true
    orderCheck.postCommit(scrolling: phase?.spec.kind.allowsRepick ?? false)
    if phase != nil, let window {
      phase?.expectedFrames += 1
      takeSample(in: window, outOfCycle: false)
      phase?.coveredFrames += 1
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
    if phase != nil, let window {
      phase?.diagnostics.outOfCycleSamples += 1
      takeSample(in: window, outOfCycle: true)
    }
    orderCheck.sampleWasTaken()
  }

  // MARK: Sampling

  private func takeSample(in window: UIWindow, outOfCycle: Bool) {
    guard var phase else { return }
    defer { self.phase = phase }
    phase.diagnostics.callbacks += 1
    let kind = phase.spec.kind
    let viewport = phase.spec.viewport
    if phase.topID == nil {
      pick(&phase, in: window)
    } else if phase.handoffPending && !outOfCycle && kind.allowsRepick {
      handOver(&phase, in: window)
    }
    let top = phase.topID.map { ProbeGeometry.observe($0, in: window, reference: phase.lastTopY) }
    if kind.allowsRepick, let top, AnchorHandoff.allowsHandoff(after: top, viewport: viewport.probeViewport) {
      phase.handoffPending = true
    }
    let secondary = phase.secondaryID.map { ProbeGeometry.observe($0, in: window, reference: phase.lastSecondaryY) }
    let rows = ProbeGeometry.rowObservations(in: window, viewport: viewport, order: rowOrder)

    let intended = outOfCycle ? 0 : pendingIntendedDelta
    let layoutChanged = outOfCycle ? false : pendingLayoutChange
    let changedRows = outOfCycle ? [] : pendingChangedRows
    let changedOrders = changedRows.compactMap(rowOrder)
    let anchorOrders = phase.pinnedIDs.compactMap { id in rowOrder(id).map { RowOrder(rowID: id, order: $0) } }
    if !outOfCycle {
      pendingIntendedDelta = 0
      pendingLayoutChange = false
      pendingChangedRows = []
    }
    if faultArmed {
      faultArmed = false
      phase.diagnostics.faultSampleIndex = phase.samples.count
    }
    recordDiagnostics(&phase, top: top, in: window)
    phase.lastTopY = top?.minY ?? phase.lastTopY
    phase.lastTopID = top?.rowID
    phase.lastSecondaryY = secondary?.minY ?? phase.lastSecondaryY
    phase.samples.append(
      ProbeSample(
        timestamp: updateTimestamp, topAnchor: top, secondaryAnchor: secondary, intendedScrollDelta: intended,
        fingerY: finger.fingerY.map(Double.init), heightChangeApplied: layoutChanged, frame: updateIndex,
        outOfCycle: outOfCycle, touching: finger.isTouching, rows: rows, changedRows: changedRows,
        changedOrders: changedOrders, anchorOrders: anchorOrders))
  }

  /// The pinned top anchor was observed outside the viewport (or off screen) at the previous sample:
  /// pin the current top anchor. The evaluator judges this frame through a bridge row.
  private func handOver(_ phase: inout ActivePhase, in window: UIWindow) {
    phase.handoffPending = false
    let viewport = phase.spec.viewport
    guard
      let picked = AnchorPicker.topAnchor(
        rows: ProbeGeometry.rowFrames(in: window, viewport: viewport), rulerY: Double(viewport.rulerY)),
      picked.frame.rowID != phase.topID
    else { return }
    phase.topID = picked.frame.rowID
    phase.pinnedIDs.append(picked.frame.rowID)
    phase.lastTopY = picked.frame.minY
    phase.diagnostics.repicks += 1
  }

  private func pick(_ phase: inout ActivePhase, in window: UIWindow) {
    let viewport = phase.spec.viewport
    let rows = ProbeGeometry.rowFrames(in: window, viewport: viewport)
    if let picked = AnchorPicker.topAnchor(rows: rows, rulerY: Double(viewport.rulerY)) {
      phase.topID = picked.frame.rowID
      phase.pinnedIDs.append(picked.frame.rowID)
      phase.lastTopY = picked.frame.minY
    }
    if phase.spec.checksSecondaryAnchor,
      let secondary = AnchorPicker.secondaryAnchor(
        rows: rows, viewport: viewport.probeViewport, excluding: phase.topID)
    {
      phase.secondaryID = secondary.rowID
      phase.lastSecondaryY = secondary.minY
    }
  }
}

/// The top anchor picked with the binding rule at one moment.
struct ProbeTopAnchor {
  let rowID: TimelineRowID
  /// Row top minus the ruler.
  let offset: Double
  let minY: Double
}

extension AnchorProbe {
  /// The top anchor right now, picked with the binding rule (for checkpoints and setup checks).
  func currentTopAnchor(viewport: TimelineViewport) -> ProbeTopAnchor? {
    guard let window,
      let picked = AnchorPicker.topAnchor(
        rows: ProbeGeometry.rowFrames(in: window, viewport: viewport), rulerY: Double(viewport.rulerY))
    else { return nil }
    return ProbeTopAnchor(rowID: picked.frame.rowID, offset: picked.offset, minY: picked.frame.minY)
  }

  private func recordDiagnostics(_ phase: inout ActivePhase, top: AnchorObservation?, in window: UIWindow) {
    guard let top, let minY = top.minY else { return }
    if let last = phase.lastTopY, phase.lastTopID == top.rowID, abs(minY - last) > Self.motionThreshold {
      lastMotionTimestamp = frameTimestamp
    }
    if let marker = ProbeGeometry.shownMarkers(for: top.rowID, in: window).first {
      let model = Double(ProbeGeometry.modelFrame(of: marker, in: window).minY)
      phase.diagnostics.maxPresentationModelGap = max(phase.diagnostics.maxPresentationModelGap, abs(model - minY))
    }
  }
}

extension ProbePhaseRecord {
  /// The phase required a secondary anchor and none could be pinned: every sample records it as missing.
  func withMissingSecondary() -> ProbePhaseRecord {
    let missing = AnchorObservation.missing(TimelineRowID("secondary-unavailable"))
    var samples = self.samples
    for index in samples.indices {
      let sample = samples[index]
      samples[index] = ProbeSample(
        timestamp: sample.timestamp, topAnchor: sample.topAnchor, secondaryAnchor: missing,
        intendedScrollDelta: sample.intendedScrollDelta, fingerY: sample.fingerY,
        heightChangeApplied: sample.heightChangeApplied, frame: sample.frame, outOfCycle: sample.outOfCycle,
        touching: sample.touching, rows: sample.rows, changedRows: sample.changedRows,
        changedOrders: sample.changedOrders, anchorOrders: sample.anchorOrders)
    }
    return ProbePhaseRecord(
      stepIndex: stepIndex, kind: kind, checksSecondaryAnchor: true, viewport: viewport,
      expectedFrames: expectedFrames, coveredFrames: coveredFrames, samples: samples,
      savedAnchorMinY: savedAnchorMinY, decayPerMillisecond: decayPerMillisecond,
      framesWithoutSample: framesWithoutSample, gesture: gesture, liftIndex: liftIndex)
  }
}

/// Records the list's pan gesture recognizer: when it began (the finger y at that moment) and the
/// velocity at its end. A target-action observer only; it never changes the recognizer.
@MainActor
final class PanGestureRecorder: NSObject {
  var onBegan: ((CGFloat) -> Void)?
  var onEnded: ((CGFloat) -> Void)?
  private weak var recognizer: UIPanGestureRecognizer?
  private weak var window: UIWindow?

  func attach(to recognizer: UIPanGestureRecognizer?, window: UIWindow?) {
    guard recognizer !== self.recognizer else { return }
    detach()
    self.recognizer = recognizer
    self.window = window
    recognizer?.addTarget(self, action: #selector(handle(_:)))
  }

  func detach() {
    recognizer?.removeTarget(self, action: #selector(handle(_:)))
    recognizer = nil
  }

  @objc private func handle(_ recognizer: UIPanGestureRecognizer) {
    switch recognizer.state {
    case .began: onBegan?(recognizer.location(in: window).y)
    case .ended, .cancelled: onEnded?(recognizer.velocity(in: window).y)
    default: break
    }
  }
}
