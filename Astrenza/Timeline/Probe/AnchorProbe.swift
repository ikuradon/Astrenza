import QuartzCore
import TimelineSpikeKit
import UIKit

/// The in-process anchor probe (plan 4.5 d). Binding semantics:
/// - Samples are taken by a run-loop observer on the main run loop (before waiting and on exit, all
///   common modes) ordered after Core Animation's commit observer, so each sample sees exactly what
///   was committed. A `CADisplayLink` only supplies timestamps and the expected frame count.
/// - Geometry comes from presentation layers (`ProbeGeometry`), never from `contentOffset`.
/// - The top anchor is pinned for the whole phase. In scroll phases it is re-picked only when its
///   predicted position (intended deltas, finger lock, nominal decay) has left the viewport.
@MainActor
final class AnchorProbe {
  /// Points beyond the viewport edge before a predicted rect counts as having left it.
  static let repickMargin = 2.0
  /// Displacement per frame below which the anchor counts as not moving.
  static let motionThreshold = 0.05

  let finger = FingerObserver()
  private(set) weak var window: UIWindow?
  private var sampleObserver: CFRunLoopObserver?
  private var displayLink: CADisplayLink?
  private var displayLinkTarget: ProbeDisplayLinkTarget?
  private let orderCheck = RunLoopOrderCheck()

  private(set) var frameIndex = 0
  private(set) var frameTimestamp = 0.0
  var orderReport: ObserverOrderReport { orderCheck.report }
  var hitch = HitchEstimator()

  /// Called on every display-link frame, before that frame's commit (harness actions, scripted scroll).
  var onFrame: ((CADisplayLink) -> Void)?
  /// Called once right after the next sample of an active phase, then cleared (fault injection).
  var afterNextSample: (() -> Void)?
  /// Set by the fault injector in the frame it shifts the list; the next sample records its index.
  var faultArmed = false

  private var phase: ActivePhase?
  private var pendingIntendedDelta = 0.0
  private var pendingHeightChange = false
  /// Timestamp of the last frame in which the pinned top anchor moved.
  private(set) var lastMotionTimestamp = 0.0

  var isAttached: Bool { window != nil }
  var isPhaseActive: Bool { phase != nil }
  /// The pinned top anchor of the active phase (`nil` before the first sample picks it).
  var pinnedTopID: TimelineRowID? { phase?.topID }
  var activeSampleCount: Int { phase?.samples.count ?? 0 }

  // MARK: Lifecycle

  func attach(to window: UIWindow) {
    guard self.window == nil else { return }
    self.window = window
    window.addGestureRecognizer(finger)

    orderCheck.install(on: window)
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let sample = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, activities, true, ProbeRunLoopOrder.sample) {
      [weak self] _, activity in
      MainActor.assumeIsolated { self?.sampleObserverFired(beforeWaiting: activity == .beforeWaiting) }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), sample, .commonModes)
    sampleObserver = sample

    let target = ProbeDisplayLinkTarget { [weak self] link in self?.frameFired(link) }
    let link = CADisplayLink(target: target, selector: #selector(ProbeDisplayLinkTarget.step(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    displayLink = link
    displayLinkTarget = target
  }

  func detach() {
    displayLink?.invalidate()
    displayLink = nil
    displayLinkTarget = nil
    if let sampleObserver { CFRunLoopObserverInvalidate(sampleObserver) }
    sampleObserver = nil
    orderCheck.remove()
    window?.removeGestureRecognizer(finger)
    window = nil
  }

  // MARK: Inputs from the harness

  /// Scroll the harness applied (points, positive = content moves up); goes into the next sample.
  func addIntendedScrollDelta(_ delta: Double) {
    pendingIntendedDelta += delta
  }

  /// A batch that changes layout was applied; the next sample is excluded from decay calibration.
  func noteHeightChange() {
    pendingHeightChange = true
  }

  // MARK: Phases

  func beginPhase(_ spec: ProbePhaseSpec) {
    pendingIntendedDelta = 0
    pendingHeightChange = false
    lastMotionTimestamp = frameTimestamp
    phase = ActivePhase(spec: spec, startFrame: frameIndex)
  }

  /// Ends the active phase and returns what the evaluator needs. `savedAnchorMinY` is for relaunch restore.
  func endPhase(savedAnchorMinY: Double? = nil) -> (record: ProbePhaseRecord, diagnostics: ProbePhaseDiagnostics)? {
    guard var phase else { return nil }
    self.phase = nil
    var decay: Double?
    if phase.spec.kind == .fling {
      decay = DecayCalibration.calibrate(samples: phase.samples)
      if decay == nil {
        decay = DecayCalibration.nominal
        phase.diagnostics.decayIsNominal = true
      }
    }
    let record = ProbePhaseRecord(
      stepIndex: phase.spec.stepIndex, kind: phase.spec.kind,
      checksSecondaryAnchor: phase.spec.checksSecondaryAnchor && !phase.diagnostics.secondaryUnavailable,
      viewport: phase.spec.viewport.probeViewport, expectedFrames: phase.expectedFrames,
      coveredFrames: phase.coveredFrames, samples: phase.samples, savedAnchorMinY: savedAnchorMinY,
      decayPerMillisecond: decay)
    return (record, phase.diagnostics)
  }

  /// The top anchor right now, picked with the binding rule (for checkpoints).
  func currentTopAnchor(rulerY: Double) -> (rowID: TimelineRowID, offset: Double)? {
    guard let window, let picked = AnchorPicker.topAnchor(rows: ProbeGeometry.rowFrames(in: window), rulerY: rulerY)
    else { return nil }
    return (picked.frame.rowID, picked.offset)
  }

  // MARK: Display link

  private func frameFired(_ link: CADisplayLink) {
    frameIndex += 1
    if let longest = phase?.diagnostics.longestFrameInterval {
      phase?.diagnostics.longestFrameInterval = max(longest, link.timestamp - frameTimestamp)
    }
    frameTimestamp = link.timestamp
    hitch.record(timestamp: link.timestamp, targetTimestamp: link.targetTimestamp)
    phase?.expectedFrames += 1
    orderCheck.frameFired()
    onFrame?(link)
  }

  // MARK: Observers

  private func sampleObserverFired(beforeWaiting: Bool) {
    orderCheck.sampleWillBeTaken()
    defer { orderCheck.sampleWasTaken(beforeWaiting: beforeWaiting) }
    guard phase != nil, let window else { return }
    takeSample(in: window)
    if let action = afterNextSample {
      afterNextSample = nil
      action()
    }
  }

  // MARK: Sampling

  private func takeSample(in window: UIWindow) {
    guard var phase else { return }
    defer { self.phase = phase }
    phase.diagnostics.callbacks += 1
    let frame = frameIndex
    let newFrame = frame != phase.lastSampleFrame
    if frame > phase.startFrame && frame != phase.lastCoveredFrame {
      phase.coveredFrames += 1
      phase.lastCoveredFrame = frame
    }
    let kind = phase.spec.kind
    // While scrolling, one sample per display frame: the deceleration model needs one displacement
    // per frame interval.
    if kind.allowsRepick && !newFrame { return }
    let fingerY = kind == .drag ? finger.fingerY.map(Double.init) : nil
    if phase.topID == nil {
      pick(&phase, in: window)
    }
    let top = observeTop(&phase, in: window, fingerY: fingerY)
    let secondary =
      phase.spec.checksSecondaryAnchor && !phase.diagnostics.secondaryUnavailable
      ? phase.secondaryID.map { ProbeGeometry.observe($0, in: window, reference: phase.lastSecondaryY) } : nil

    let intended = pendingIntendedDelta
    let heightChanged = pendingHeightChange
    if !newFrame && intended == 0 && !heightChanged && !faultArmed, let last = phase.samples.last,
      last.topAnchor == top, last.secondaryAnchor == secondary, last.fingerY == fingerY
    {
      phase.diagnostics.duplicateSamplesSkipped += 1
      return
    }
    pendingIntendedDelta = 0
    pendingHeightChange = false
    if faultArmed {
      faultArmed = false
      phase.diagnostics.faultSampleIndex = phase.samples.count
    }
    phase.predictor.update(
      observation: top, kind: kind, timestamp: frameTimestamp, intended: intended, fingerY: fingerY)
    recordDiagnostics(&phase, top: top, in: window)
    phase.lastTopY = top?.minY
    phase.lastTopID = top?.rowID
    phase.lastSecondaryY = secondary?.minY
    phase.samples.append(
      ProbeSample(
        timestamp: frameTimestamp, topAnchor: top, secondaryAnchor: secondary, intendedScrollDelta: intended,
        fingerY: fingerY, heightChangeApplied: heightChanged))
    phase.lastSampleFrame = frame
  }

  /// Observes the pinned top anchor. In scroll phases, re-picks first when the pinned anchor's
  /// predicted position has left the viewport.
  private func observeTop(_ phase: inout ActivePhase, in window: UIWindow, fingerY: Double?) -> AnchorObservation? {
    guard let topID = phase.topID else { return nil }
    let current = ProbeGeometry.observe(topID, in: window, reference: phase.lastTopY)
    guard phase.spec.kind.allowsRepick,
      let predicted = phase.predictor.predict(
        timestamp: frameTimestamp, intended: pendingIntendedDelta, fingerY: fingerY),
      isOutside(predicted, height: phase.predictor.height, phase.spec.viewport),
      let picked = AnchorPicker.topAnchor(
        rows: ProbeGeometry.rowFrames(in: window), rulerY: Double(phase.spec.viewport.rulerY)),
      picked.frame.rowID != topID
    else { return current }
    phase.topID = picked.frame.rowID
    phase.predictor.repick(timestamp: frameTimestamp)
    phase.diagnostics.repicks += 1
    return ProbeGeometry.observe(picked.frame.rowID, in: window, reference: picked.frame.minY)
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

  private func pick(_ phase: inout ActivePhase, in window: UIWindow) {
    let rows = ProbeGeometry.rowFrames(in: window)
    if let picked = AnchorPicker.topAnchor(rows: rows, rulerY: Double(phase.spec.viewport.rulerY)) {
      phase.topID = picked.frame.rowID
      phase.lastTopY = picked.frame.minY
    }
    if phase.spec.checksSecondaryAnchor {
      if let secondary = AnchorPicker.midAnchor(rows: rows, viewport: phase.spec.viewport.probeViewport),
        secondary.rowID != phase.topID
      {
        phase.secondaryID = secondary.rowID
        phase.lastSecondaryY = secondary.minY
      } else {
        phase.diagnostics.secondaryUnavailable = true
      }
    }
  }

  private func isOutside(_ minY: Double, height: Double, _ viewport: TimelineViewport) -> Bool {
    minY + height < Double(viewport.minY) - Self.repickMargin || minY > Double(viewport.maxY) + Self.repickMargin
  }
}
