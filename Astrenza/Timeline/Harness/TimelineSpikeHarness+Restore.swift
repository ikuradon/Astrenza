import QuartzCore
import SwiftUI
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Relaunch checkpoints and restore, and the smoothness soak.
extension TimelineSpikeHarness {
  // MARK: Relaunch restore

  func checkpoint(_ step: ScenarioStep, store: TimelineStore, seed: UInt64) -> SpikePhaseReport {
    guard let viewport, let top = probe.currentTopAnchor(viewport: viewport) else {
      return failedPhase(step, reason: "no anchor to checkpoint")
    }
    store.persistReadingAnchor()
    let saved = SpikeCheckpoint(
      implementation: configuration.implementation.rawValue, seed: seed, rowID: top.rowID, offset: top.offset,
      viewport: [Double(viewport.rulerY), Double(viewport.minY), Double(viewport.maxY)],
      mutations: mutationLog + appliedLateRecords(store),
      readingAnchorReported: store.readingAnchor != nil)
    saved.save()
    updateSeed {
      $0.restorePending = true
      $0.checkpoint = saved.summary
    }
    return SpikePhaseReport(stepIndex: step.index, kind: step.phase).skipping("measured after relaunch")
  }

  /// Measures the restore of each saved checkpoint. Only a launch with exactly one seed is a cold
  /// restore; the candidate gate requires one launch per seed.
  func runRestore() async {
    let restoreStep = SpikeScenario(seed: 1, kind: .full, timeScale: configuration.timeScale).steps.last
    let step = ScenarioStep(
      index: restoreStep?.index ?? 0, action: .relaunchCheckpoint, phase: .relaunchRestore,
      duration: max(restoreStep?.duration ?? 2, 1), growthPlacement: .none)
    var cold = configuration.seeds.count == 1
    for seed in configuration.seeds {
      let startTime = CACurrentMediaTime()
      report.currentSeed = seed
      var seedReport = SpikeSeedReport(seed: seed)
      guard let saved = SpikeCheckpoint.load(implementation: configuration.implementation.rawValue, seed: seed)
      else {
        seedReport.setupError = "no relaunch checkpoint for this implementation and seed"
        report.seeds.append(seedReport)
        continue
      }
      seedReport.coldLaunch = cold
      seedReport.checkpoint = saved.summary
      cold = false
      report.seeds.append(seedReport)
      let phase = await measureRestore(step, seed: seed, saved: saved)
      SpikeCheckpoint.remove(implementation: configuration.implementation.rawValue, seed: seed)
      updateSeed {
        $0.phases = [phase]
        $0.passed = $0.setupError == nil && phase.status == .passed
        $0.seconds = CACurrentMediaTime() - startTime
      }
      publish(writeFile: true)
    }
  }

  /// Rebuilds the store with the checkpoint's structure, gives the implementation the persisted anchor
  /// before its first frame, and measures from before the list exists (the probe already watches for
  /// the saved row).
  private func measureRestore(_ step: ScenarioStep, seed: UInt64, saved: SpikeCheckpoint) async -> SpikePhaseReport {
    let savedViewport = TimelineViewport(rulerY: saved.viewport[0], minY: saved.viewport[1], maxY: saved.viewport[2])
    viewport = savedViewport
    let store = TimelineStore(
      seed: seed, timeScale: configuration.timeScale, resolvesEnabled: configuration.scenario == .full,
      persistenceScope: configuration.implementation.rawValue)
    for mutation in saved.mutations {
      switch mutation.kind {
      case .insertAtTop: store.enqueue(.insertAtTop(count: mutation.count))
      case .loadGap: if let gapID = store.gapID { store.enqueue(.loadGap(gapID, count: mutation.count)) }
      case .insertLate:
        if let row = mutation.rowID { store.enqueue(.insertLate(after: TimelineRowID(row), count: mutation.count)) }
      case .removeLate: if let row = mutation.rowID { store.enqueue(.removeLate(TimelineRowID(row))) }
      }
    }
    // Twice: a replayed late change whose row the replayed structure creates waits for that batch.
    store.tick(now: CACurrentMediaTime())
    store.tick(now: CACurrentMediaTime())
    store.acknowledgeNewPosts()
    store.growthGate = { _ in false }
    if let persisted = store.loadPersistedAnchor() {
      store.requestRestore(persisted, holdsPosition: true)
    } else {
      updateSeed { $0.setupError = "the implementation persisted no reading anchor" }
    }
    probe.listViewport = { [weak store] in store?.viewport }
    defer { probe.listViewport = nil }
    probe.beginPhase(
      ProbePhaseSpec(
        stepIndex: step.index, kind: .relaunchRestore, checksSecondaryAnchor: false, viewport: savedViewport,
        pinnedTopID: saved.rowID))
    let phaseStart = CACurrentMediaTime()
    show(store)
    // Duration and a minimum number of presented frames: a list that stalls the main thread right after
    // launch must still be observed once it draws (the stall shows in `longestFrameInterval`).
    var frames = 0
    _ = await wait(timeout: .infinity) { [weak self] in
      guard let self else { return true }
      frames += 1
      return self.now - phaseStart >= step.duration && frames >= Self.minimumRestoreFrames && store.viewport.maxY > 0
    }
    // Each sample is judged against the list's ruler at that sample plus the saved offset.
    var phase = await finishPhase(
      step, seed: seed, startTime: phaseStart, savedAnchorMinY: Double(savedViewport.rulerY) + saved.offset,
      savedAnchorOffset: saved.offset)
    validateRestore(&phase, store: store, saved: saved, savedViewport: savedViewport)
    return phase
  }

  static let minimumRestoreFrames = 60
  /// Ruler difference between the saved and the restored list that counts as a move (floating-point noise
  /// of layout, far below a pixel).
  static let rulerTolerance = 0.01

  /// The restore is judged against the contemporaneous ruler; a restored list whose ruler moved at all
  /// from the saved one (more than `rulerTolerance`, sub-pixel noise), or whose viewport differs by more
  /// than 0.5 pt, is still a setup error. The samples count only with the observer order verified in this
  /// launch (else inconclusive).
  private func validateRestore(
    _ phase: inout SpikePhaseReport, store: TimelineStore, saved: SpikeCheckpoint, savedViewport: TimelineViewport
  ) {
    let shown = store.viewport
    if abs(shown.rulerY - savedViewport.rulerY) > Self.rulerTolerance || abs(shown.minY - savedViewport.minY) > 0.5
      || abs(shown.maxY - savedViewport.maxY) > 0.5
    {
      updateSeed {
        $0.setupError =
          "the restored list's viewport \([shown.rulerY, shown.minY, shown.maxY]) differs from the saved one "
          + "\(saved.viewport)"
      }
    }
    let order = probe.orderReport
    if !order.samplingAfterCommitVerified {
      phase.inconclusive.append(
        "observer order not verified at the end of the restore (frame \(order.frameCommittedAtSample)/"
          + "\(order.frameChecks), next \(order.nextCommittedAtNextUpdate)/\(order.nextChecks))")
      if phase.status == .passed { phase.status = .inconclusive }
    }
  }

  // MARK: Smoothness soak

  /// Keeps resolves (all growth allowed), top inserts and a gap load running while a UI test scrolls.
  /// Only the hitch estimate is reported; the anchor is not judged. Mutations applied while the list is
  /// scrolling are counted (`soakMutationsWhileScrolling`), so the hitch number is tied to a workload.
  func runSoak() async {
    let seed = configuration.seed
    let store = makeStore(seed: seed)
    store.growthGate = nil
    let scenario = SpikeScenario(seed: seed, kind: .full, timeScale: configuration.timeScale)
    if let error = await waitForList(store) {
      report.notes.append(error)
      publish(writeFile: true)
      return
    }
    _ = await jump(store, to: TimelineAnchor(rowID: store.rows[scenario.startRowIndex].id, offset: 0))
    report.state = .soaking
    var driver = SoakDriver(seed: seed, start: now)
    var nextPublish = now + 1
    soakScrolling = { [weak self] in self?.probe.hitch.active ?? false }
    stepTick = { [weak self] now in
      guard let self, let window = self.probe.window, let viewport = self.viewport else { return }
      let scrollView = ProbeGeometry.listScrollView(in: window, viewport: viewport)
      let scrolling = scrollView.map { $0.isDragging || $0.isDecelerating } ?? false
      self.probe.hitch.active = scrolling
      driver.tick(
        now: now, store: store, window: window, viewport: viewport,
        dragged: scrollView.map { $0.isTracking && $0.isDragging } ?? false)
      if now >= nextPublish {
        nextPublish = now + 1
        self.report.hitchMillisecondsPerSecond = self.probe.hitch.millisecondsPerSecond
        self.report.hitchMeasuredSeconds = self.probe.hitch.activeSeconds
        self.publish(writeFile: true)
      }
    }
    publish(writeFile: true)
  }
}

/// Seeded soak load: top inserts every 0.3-1.2 s, unclamped growth on a visible row every 0.2-0.8 s,
/// and one gap load after 3 s, enqueued in the first frame a finger drags the list (tracking and dragging), so
/// it applies while the finger drags it: a gap load enqueued while the list decelerates waits for the stop
/// (momentum hold, decision 0002), and the soak requires the gap load to apply while the list scrolls. The store
/// ticks on its own display link, so the drag's first frame leaves it the whole drag (a fast swipe lasts a few
/// frames; before the pan begins, a touch is not yet a scroll).
///
/// The timed growth mostly lands while the list decelerates, and the hold then applies it at the stop, which is
/// not scrolling: a run could apply none of it while scrolling. So the first frame of every drag also enqueues
/// one growth on a visible row (from its own generator, so the timed draws stay the same), which applies while
/// the finger drags the list, and the soak's "growth applied while scrolling" requirement rests on it.
private struct SoakDriver {
  private var generator: SeededGenerator
  /// Draws of the per-drag growth.
  private var dragGenerator: SeededGenerator
  private var nextInsert: Double
  private var nextGrowth: Double
  private let gapAt: Double
  private var gapLoaded = false
  private var wasDragged = false

  init(seed: UInt64, start: Double) {
    generator = SeededGenerator(seed: seed).fork(0x50A4)
    dragGenerator = SeededGenerator(seed: seed).fork(0x50A5)
    nextInsert = start + generator.double(in: 0.3...1.2)
    nextGrowth = start + generator.double(in: 0.2...0.8)
    gapAt = start + 3
  }

  @MainActor
  mutating func tick(now: Double, store: TimelineStore, window: UIWindow, viewport: TimelineViewport, dragged: Bool) {
    if now >= nextInsert {
      store.enqueue(.insertAtTop(count: generator.int(in: 1...5)))
      nextInsert = now + generator.double(in: 0.3...1.2)
    }
    if now >= nextGrowth {
      Self.enqueueGrowth(store: store, window: window, viewport: viewport, using: &generator)
      nextGrowth = now + generator.double(in: 0.2...0.8)
    }
    if dragged && !wasDragged {
      Self.enqueueGrowth(store: store, window: window, viewport: viewport, using: &dragGenerator)
    }
    if !gapLoaded && dragged && !wasDragged && now >= gapAt, let gapID = store.gapID {
      store.enqueue(.loadGap(gapID, count: 40))
      gapLoaded = true
    }
    wasDragged = dragged
  }

  /// Unclamped growth on a visible row. Visible rows only, in a stable order (position, then id), so the seed picks
  /// the same kind of row.
  @MainActor
  private static func enqueueGrowth(
    store: TimelineStore, window: UIWindow, viewport: TimelineViewport, using generator: inout SeededGenerator
  ) {
    let rows = ProbeGeometry.rowFrames(in: window, viewport: viewport)
      .sorted { ($0.minY, $0.rowID.rawValue) < ($1.minY, $1.rowID.rawValue) }
    guard !rows.isEmpty else { return }
    let row = rows[generator.int(in: 0...(rows.count - 1))]
    store.enqueue(.growth(row.rowID, points: Double(generator.int(in: ResolveScheduleBuilder.growthRange))))
  }
}
