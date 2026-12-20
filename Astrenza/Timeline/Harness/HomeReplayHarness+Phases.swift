import TimelineSources

// Debug builds on the simulator only (decision 0002, M2b-6b part 2): the real-data mode of the local gate.
#if DEBUG
  import HomeTimeline
  import QuartzCore
  import SwiftUI
  import TimelineSpikeKit
  import UIKit

  /// One step of a seed's home replay.
  struct HomeReplayStep: Sendable {
    enum Action: Sendable {
      /// The reader rests while the trace replays up to `through` virtual milliseconds (the trace's end when `nil`).
      case read(through: Int64?)
      /// A real drag down the list.
      case drag(distance: Double, duration: Double)
      /// A real fling down the list.
      case fling(distance: Double)
      /// The reader taps the gap row of the trace's gap load `load` (UX-3), resting; the load ends as `outcome` says.
      case loadGap(load: Int, outcome: HomeReplayGapOutcome)
      /// The in-process relaunch restores the saved reading position (UX-2).
      case relaunch
      /// The reader taps the relaunched list's scan row where its place names `end`, resting.
      case scan(end: HomeLoadEnd)
    }

    let index: Int
    let kind: ProbePhaseKind
    let action: Action
    /// Seconds an interaction lasts at least, from the touch-down.
    var duration = 1.0

    /// The steps of every seed. The first phase covers the sync's first pages, relay C's history arriving as late
    /// inserts, and the first profiles; the drag and the fling come while the live posts arrive; the fifth phase
    /// replays the rest of the trace. Then the trace's gap loads, each on a tap of its row: relay B's gap in the middle
    /// (posts apply above the row), the gap at the bottom while relay A drops (the load stalls), the same gap once
    /// relay A is back (it closes); the relaunch, with more posts above the saved one than its window reads; and a tap
    /// on its scan row from each half of the list: the lower half loads the newer end, the upper half the older end.
    static let all = [
      HomeReplayStep(index: 0, kind: .topInserts, action: .read(through: 12_000)),
      HomeReplayStep(index: 1, kind: .drag, action: .drag(distance: -260, duration: 1.0)),
      HomeReplayStep(index: 2, kind: .resolves, action: .read(through: 30_000)),
      HomeReplayStep(index: 3, kind: .fling, action: .fling(distance: -420), duration: 1.5),
      HomeReplayStep(index: 4, kind: .resolves, action: .read(through: nil)),
      HomeReplayStep(index: 5, kind: .gapLoad, action: .loadGap(load: 0, outcome: .loaded)),
      HomeReplayStep(index: 6, kind: .gapLoad, action: .loadGap(load: 1, outcome: .failed)),
      HomeReplayStep(index: 7, kind: .gapLoad, action: .loadGap(load: 2, outcome: .closed)),
      HomeReplayStep(index: 8, kind: .relaunchRestore, action: .relaunch, duration: 2),
      HomeReplayStep(index: 9, kind: .gapLoad, action: .scan(end: .newer)),
      HomeReplayStep(index: 10, kind: .gapLoad, action: .scan(end: .older)),
    ]
  }

  /// Phases of the home replay: static reading, real interactions and the fling's momentum hold.
  extension HomeReplayHarness {
    /// Frame steps of virtual time per display frame while the reader rests (100 ms of the trace per frame).
    static let readingRate = 2
    /// Frame steps per display frame a drag replays while the synthetic gate would let growth apply.
    static let dragRate = 4

    func runStep(_ step: HomeReplayStep, seed: UInt64, source: HomeTimelineSource) async -> SpikePhaseReport {
      switch step.action {
      case .read(let end):
        return await runReading(step, seed: seed, through: end ?? workload.duration)
      case .drag(let distance, let duration):
        let request = interactionRequest(kind: .drag, distance: distance, duration: duration)
        return await runInteractionStep(step, seed: seed, source: source, request: request)
      case .fling(let distance):
        let request = interactionRequest(kind: .fling, distance: distance, duration: 0.15)
        let phase = await runInteractionStep(step, seed: seed, source: source, request: request)
        previews.stopParking(at: virtualTime)
        return phase
      case .loadGap(let load, let outcome):
        return await runGapLoad(step, seed: seed, load: load, outcome: outcome)
      case .relaunch:
        return await runRelaunch(step, seed: seed)
      case .scan(let end):
        return await runScanLoad(step, seed: seed, end: end)
      }
    }

    // MARK: Reading

    /// The reader rests while the trace replays to `end`: the pinned top anchor must stay within 1 pt whatever the
    /// batches apply (top inserts, late inserts and removals off screen, appends, resolves).
    private func runReading(_ step: HomeReplayStep, seed: UInt64, through end: Int64) async -> SpikePhaseReport {
      guard let viewport else { return failedPhase(step, reason: "no viewport") }
      await waitForQuiet()
      probe.beginPhase(
        ProbePhaseSpec(stepIndex: step.index, kind: step.kind, checksSecondaryAnchor: false, viewport: viewport))
      let phaseWorkload = PhaseWorkload(step: step.index)
      currentWorkload = phaseWorkload
      defer { currentWorkload = nil }
      let batchesBefore = phaseBatches
      guard await wait(timeout: 3, until: { [probe] in probe.activeSampleCount > 0 }) else {
        return await finishPhase(step, seed: seed, startTime: now, workload: phaseWorkload)
      }
      let startTime = now
      // At least to the trace's next batch, so every reading phase applies one.
      let target = min(max(end, nextBatchAt ?? end), workload.duration)
      feedRate = { Self.readingRate }
      let seconds = max(0, Double(target) - Double(virtualTime)) / 1000 / Double(Self.readingRate) * 3 + 10
      let reached = await wait(timeout: seconds) { [weak self] in
        guard let self else { return true }
        return self.virtualTime >= target && !self.feeding
      }
      feedRate = { 0 }
      if !reached {
        phaseWorkload.inconclusive.append("the replay did not reach \(target) ms within \(Int(seconds)) s")
      }
      phaseWorkload.require("batches of the trace applied in the phase") { [weak self] _ in
        (self?.phaseBatches ?? 0) > batchesBefore
      }
      // The last batches apply and are sampled before the phase closes.
      await waitForQuiet()
      _ = await wait(frames: 2)
      return await finishPhase(step, seed: seed, startTime: startTime, workload: phaseWorkload)
    }

    // MARK: Interactions

    /// Attempts of a real interaction, as in the synthetic gate (`InteractionAttempts`, without hitch retries): an
    /// attempt that is inconclusive is repeated (three attempts that count at most, a touch-gap attempt not counted,
    /// six in all); a failure is final.
    private func runInteractionStep(
      _ step: HomeReplayStep, seed: UInt64, source: HomeTimelineSource, request: SpikeInteractionRequest?
    ) async -> SpikePhaseReport {
      guard configuration.interactive else {
        return SpikePhaseReport(stepIndex: step.index, kind: step.kind)
          .skipping("real \(step.kind.rawValue) needs XCUITest (-TimelineInteractive YES)")
      }
      guard var request else { return failedPhase(step, reason: "no viewport") }
      var attempts: [SpikePhaseReport] = []
      var outcomes: [InteractionAttempts.Outcome] = []
      for attempt in 1...InteractionAttempts.maximum {
        request.attempt = attempt
        var phase = await runInteraction(step, seed: seed, source: source, request: request)
        outcomes.append(phase.attemptOutcome)
        if !InteractionAttempts.repeats(after: outcomes) {
          phase.attempts = attempts
          phase.hitchRetries = 0
          return phase
        }
        report.notes.append(
          "seed \(seed) step \(step.index) \(request.kind.rawValue) attempt \(attempt) inconclusive"
            + (phase.touchGapInconclusive ? " (touch gap, not counted)" : "") + ": "
            + phase.inconclusive.prefix(2).joined(separator: "; "))
        attempts.append(phase)
        await showWaitingChanges(source)
      }
      return failedPhase(step, reason: "no attempt")
    }

    /// A real drag or fling: the harness asks XCUITest for it and measures it from the touch-down. A drag ends at the
    /// lift; a fling at the lift and through the deceleration until the motion has stopped and the hold drained.
    private func runInteraction(
      _ step: HomeReplayStep, seed: UInt64, source: HomeTimelineSource, request: SpikeInteractionRequest
    ) async -> SpikePhaseReport {
      guard let viewport, let window = probe.window else { return failedPhase(step, reason: "no viewport") }
      probe.observeGestures(of: ProbeGeometry.listScrollView(in: window, viewport: viewport))
      // The touch-down starts away from earlier batches: the commit before it is the first sample's reference.
      await waitForQuiet()
      let times = InteractionTimes()
      armTouch(
        times,
        spec: ProbePhaseSpec(stepIndex: step.index, kind: step.kind, checksSecondaryAnchor: false, viewport: viewport))
      let recorder = request.kind == .fling ? startHoldRecording(source, attempt: request.attempt) : nil
      defer {
        (probe.finger.onTouchBegan, probe.finger.onTouchEnded) = (nil, nil)
        probe.capturesIdleRows = false
        feedRate = { 0 }
        stopHoldRecording(source)
      }
      publishRequest(request)
      let phaseWorkload = PhaseWorkload(step: step.index)
      currentWorkload = phaseWorkload
      defer { currentWorkload = nil }
      let performed = await wait(timeout: 120) { times.start != nil }
      publishRequest(nil)
      guard performed, let startTime = times.start else {
        return failedPhase(step, reason: "\(request.kind.rawValue) was not performed within 120 s")
      }
      feedRate = { [weak self] in self?.interactionFeedRate(request, times: times, recorder: recorder) ?? 0 }
      if request.kind == .drag {
        // A logged batch (one that changed the layout) applied after the drag's first sample: anchoring under a drag
        // is exercised on real data.
        phaseWorkload.require("a batch of the trace applied while the drag was sampled") { [weak phaseWorkload] _ in
          phaseWorkload?.applied.contains { ($0.sample ?? 0) > 0 } ?? false
        }
      }
      if let recorder {
        phaseWorkload.require("a top insert of the trace held during the deceleration and released in the phase") {
          _ in recorder.releasedHeldInsert
        }
      }
      _ = await wait(timeout: request.kind == .drag ? 30 : 15) { [weak self] in
        self?.interactionEnded(request.kind, minimum: startTime + step.duration, liftTime: times.lift) ?? true
      }
      feedRate = { 0 }
      var phase = await finishInteractionPhase(
        step, seed: seed, startTime: startTime, workload: phaseWorkload, recorder: recorder)
      phase.coastInsert = recorder?.spare?.rawValue
      if let recorder, phase.status == .passed { workload.heldReleased += recorder.releasedHeldInserts }
      await settle()
      phase.seconds = now - startTime
      return phase
    }

    /// Frame steps to replay now in an interaction. A drag replays where the synthetic gate lets growth apply (after
    /// the touch-down's samples and the content following the finger, away from the lift and from an expected
    /// handoff). A fling replays one batch per frame from `liftClearance` after the lift while the list decelerates
    /// fast enough to keep decelerating for many frames, until the list holds a top insert (`HomeReplayCoast`); then it
    /// pauses, so the hold's release is the phase's only structure change.
    private func interactionFeedRate(
      _ request: SpikeInteractionRequest, times: InteractionTimes, recorder: HomeHoldRecorder?
    ) -> Int {
      guard let startTime = times.start, probe.activeSampleCount >= TimelineSpikeHarness.touchDownClearance,
        !probe.handoffExpected(withinSamples: TimelineSpikeHarness.handoffClearance), !feeding
      else { return 0 }
      switch request.kind {
      case .drag:
        let open = probe.contentFollowed && times.lift == nil && now - startTime < 0.2 + request.duration
        return open ? Self.dragRate : 0
      case .fling:
        guard let liftTime = times.lift, !probe.finger.isTouching,
          now - liftTime >= TimelineSpikeHarness.liftClearance,
          probe.anchorSpeed >= TimelineSpikeHarness.flingGrowthMinimumSpeed,
          source?.growthHold?.isDecelerating == true, let recorder, let coast
        else { return 0 }
        return coast.steps(holdsInsert: recorder.holdsInsert, virtualTime: virtualTime, nextBatchAt: nextBatchAt)
      }
    }

    /// Starts the phase at the touch-down and records the lift. Until the touch-down the probe keeps the rows of each
    /// idle commit: the reference of the first touched sample.
    private func armTouch(_ times: InteractionTimes, spec: ProbePhaseSpec) {
      probe.idleViewport = spec.viewport
      probe.capturesIdleRows = true
      probe.finger.onTouchBegan = { [weak self] in
        guard let self, !self.probe.isPhaseActive else { return }
        self.probe.beginPhase(spec)
        self.probe.capturesIdleRows = false
        times.start = self.probe.frameTimestamp
      }
      probe.finger.onTouchEnded = { [weak self] in
        guard let self, times.start != nil, times.lift == nil else { return }
        (times.lift, times.liftFrame) = (self.now, self.probe.frameIndex)
      }
    }

    /// Drag: ends 50 ms after the lift. Fling: at least `minimum` (the step's duration from the touch-down) and 0.2 s
    /// after the lift, and the list has not moved for 0.3 s.
    private func interactionEnded(_ kind: SpikeInteractionRequest.Kind, minimum: Double, liftTime: Double?) -> Bool {
      guard let liftTime else { return false }
      switch kind {
      case .drag: return now - liftTime > 0.05
      case .fling: return now >= minimum && now - liftTime >= 0.2 && now - probe.lastMotionTimestamp >= 0.3
      }
    }

    /// Unmeasured settle after an interaction, so the next phase starts from rest.
    private func settle() async {
      _ = await wait(timeout: 3) { [weak self] in
        guard let self else { return true }
        return !self.probe.finger.isTouching && self.listIsAtRest()
      }
    }

    private func publishRequest(_ request: SpikeInteractionRequest?) {
      switch request?.kind {
      case .drag: report.state = .awaitingDrag
      case .fling: report.state = .awaitingFling
      case nil: report.state = .running
      }
      report.request = request
      publish()
    }

    private func interactionRequest(
      kind: SpikeInteractionRequest.Kind, distance: Double, duration: Double
    ) -> SpikeInteractionRequest? {
      guard let viewport else { return nil }
      let low = Double(viewport.minY) + 40
      let high = Double(viewport.maxY) - 40
      let middle = (low + high) / 2
      let clamp = { (value: Double) in min(max(value, low), high) }
      let x = Double(probe.window?.bounds.midX ?? 200)
      return SpikeInteractionRequest(
        kind: kind, x: x, fromY: clamp(middle - distance / 2), toY: clamp(middle + distance / 2), duration: duration)
    }

    func listIsAtRest() -> Bool {
      guard let window = probe.window, let viewport,
        let scrollView = ProbeGeometry.listScrollView(in: window, viewport: viewport)
      else { return true }
      return !scrollView.isDragging && !scrollView.isDecelerating
    }

    // MARK: Momentum hold

    /// Starts recording the source's hold events in the phase: the sample that presents each release, and the batch
    /// that applies it (`batchApplied`), and the attempt's coast (`HomeReplayCoast`).
    private func startHoldRecording(_ source: HomeTimelineSource, attempt: Int) -> HomeHoldRecorder {
      let recorder = HomeHoldRecorder(source: source)
      holdRecorder = recorder
      coast = HomeReplayCoast(attempt: attempt)
      source.changes.onHoldRelease = { [weak self, recorder] release in
        guard let self, self.probe.isPhaseActive, !recorder.isClosed else { return }
        // The batch is presented by the next sample.
        recorder.presentations[release.time] = SpikeHoldRelease.Presentation(
          sample: self.probe.activeSampleCount, frame: self.probe.updateIndex + 1)
      }
      return recorder
    }

    private func stopHoldRecording(_ source: HomeTimelineSource) {
      source.changes.onHoldRelease = nil
      holdRecorder = nil
      coast = nil
    }

    /// Ends an interaction's phase. A fling first waits (bounded) for the list to stop, for the hold to drain and for
    /// the release's commits; its hold evidence is taken when the probe closes the phase.
    private func finishInteractionPhase(
      _ step: HomeReplayStep, seed: UInt64, startTime: Double, workload phaseWorkload: PhaseWorkload,
      recorder: HomeHoldRecorder?
    ) async -> SpikePhaseReport {
      guard let recorder else {
        return await finishPhase(step, seed: seed, startTime: startTime, workload: phaseWorkload)
      }
      var waits = HoldWaits()
      waits.listStopped = await wait(timeout: TimelineSpikeHarness.holdStopTimeout) { [weak self] in
        self?.listIsAtRest() ?? true
      }
      let changes = recorder.source.changes
      waits.drained =
        waits.listStopped
        ? await wait(timeout: TimelineSpikeHarness.holdDrainTimeout) { changes.heldCount == 0 } : changes.heldCount == 0
      if waits.drained && !recorder.presentations.isEmpty {
        waits.releaseSettled = await wait(timeout: TimelineSpikeHarness.holdSettleTimeout) { [probe] in
          (probe.commitsSinceLayoutChange ?? .max) > TimelineSpikeHarness.quietCommits
        }
      }
      let label = "seed \(seed) step \(step.index) [\(step.kind.rawValue)] hold"
      probe.onPhaseClosed = { [recorder] in recorder.close(waits: waits, workload: phaseWorkload, label: label) }
      var phase = await finishPhase(step, seed: seed, startTime: startTime, workload: phaseWorkload)
      probe.onPhaseClosed = nil
      phase.hold = recorder.evidence
      workload.growthsHeld +=
        recorder.evidence?.items.filter { $0.kind == GrowthHoldItemKind.layout.rawValue }.count ?? 0
      workload.mediaGrowthsHeld += heldGrowths(recorder.evidence, grown: grown.mediaBySequence)
      workload.repostGrowthsHeld += heldGrowths(recorder.evidence, grown: grown.repostBySequence)
      workload.linkGrowthsHeld += heldGrowths(recorder.evidence, grown: grown.linkBySequence)
      workload.quoteGrowthsHeld += heldGrowths(recorder.evidence, grown: grown.quoteBySequence)
      return phase
    }

    // MARK: Finish

    /// Judges the phase with the evaluator, as the synthetic gate does; `saved`: a restore's checkpoint.
    func finishPhase(
      _ step: HomeReplayStep, seed: UInt64, startTime: Double, workload phaseWorkload: PhaseWorkload,
      saved: (minY: Double, offset: Double)? = nil
    ) async -> SpikePhaseReport {
      var phase = SpikePhaseReport(stepIndex: step.index, kind: step.kind)
      guard
        let (record, diagnostics) = await probe.endPhase(savedAnchorMinY: saved?.minY, savedAnchorOffset: saved?.offset)
      else {
        return failedPhase(step, reason: "probe phase was not active")
      }
      let result = evaluator.evaluate(seed: seed, phase: record)
      phase.maxDeviation = result.maxDeviation
      phase.sampleCount = result.sampleCount
      phase.coveredFrames = result.coveredFrames
      phase.expectedFrames = result.expectedFrames
      phase.travel = TimelineSpikeHarness.travel(of: record.samples)
      phase.seconds = now - startTime
      phase.failures = result.failures.map(\.description) + phaseWorkload.failures
      phase.inconclusive = result.inconclusive.map(\.description) + phaseWorkload.inconclusive
      phase.handoffs = result.handoffs.count
      phase.startAnchor = record.samples.first?.topAnchor
      phase.requirements = phaseWorkload.requirements.map { SpikeRequirement(name: $0.name, met: $0.check(record)) }
      for requirement in phase.requirements where !requirement.met {
        phase.inconclusive.append("required but not observed: \(requirement.name)")
      }
      phase.addGesture(of: record, result: result)
      phase.status = !phase.failures.isEmpty ? .failed : (phase.inconclusive.isEmpty ? .passed : .inconclusive)
      if record.kind == .drag || record.kind == .fling {
        phase.addHitchEvidence(of: record, result: result)
      }
      phase.diagnostics = diagnostics
      if configuration.dumpSamples {
        phase.samples = record.samples
        phase.judgeInput = ProbeJudgeInput(record)
      }
      return phase
    }
  }
#endif
