// Debug builds on the simulator only (decision 0002, M2b-6b part 2): the real-data mode of the local gate.
#if DEBUG
  import Foundation
  import HomeTimeline
  import QuartzCore
  import SwiftUI
  import TimelineSpikeKit
  import UIKit

  /// Replays recorded home traces (`HomeReplayTrace`) into the real home timeline and judges it with the same anchor
  /// probe and evaluator as the synthetic gate (TL-1 on real data). The app path is the one the Home tab uses: a
  /// verified in-memory store, `HomeFeed` reading off the main actor, `HomeTimelineSource` and the collection list
  /// (`HomeReplayFeed`). It creates no account session, opens no database, reads no keychain and writes no defaults.
  ///
  /// Per seed: the first page from the store, then the trace's batches in virtual time, which advances only while a
  /// phase lets it (`feedRate`). A static phase reads at rest while the batches apply (the post being read must not
  /// move). A real drag replays where the synthetic gate lets growth apply. A real fling replays from the lift
  /// on, while the list decelerates, until a top insert is held. The held insert must then apply in one batch when the
  /// momentum ends. Between phases, the late changes waiting on screen (rule R11) apply, as a tap on the pill would
  /// apply them. Results go to the status accessibility element (compact JSON, for XCUITest) and to
  /// `<report name>.json` (the full report, for the strict checker).
  @MainActor @Observable
  final class HomeReplayHarness {
    let configuration: HomeReplayConfiguration
    /// The home source of the seed being replayed; the screen shows its list.
    private(set) var source: HomeTimelineSource?
    /// Changes whenever a new source is shown, so the list view is created fresh.
    private(set) var generation = 0
    /// Compact report JSON for the status accessibility element.
    private(set) var status = "{}"
    /// The list's geometry as the screen reports it (`onGeometryChange`).
    @ObservationIgnored var listViewport = TimelineViewport.zero

    @ObservationIgnored let probe = AnchorProbe()
    @ObservationIgnored var report: SpikeRunReport
    @ObservationIgnored var started = false
    @ObservationIgnored var waiters: [FrameWaiter] = []
    /// The run's viewport, frozen when the first seed's list showed rows.
    @ObservationIgnored var viewport: TimelineViewport?
    @ObservationIgnored var now = CACurrentMediaTime()
    @ObservationIgnored var currentWorkload: PhaseWorkload?
    @ObservationIgnored var batchSequence = 0
    /// Fling: the hold events of the phase being measured.
    @ObservationIgnored var holdRecorder: HomeHoldRecorder?
    /// Frame steps of the trace (`HomeReplayTrace.frameStep` each) to replay in the next display frame; 0 pauses.
    @ObservationIgnored var feedRate: @MainActor () -> Int = { 0 }
    @ObservationIgnored var feed: HomeReplayFeed?
    /// Virtual milliseconds of the trace replayed so far.
    @ObservationIgnored var virtualTime: Int64 = 0
    /// What the seed's trace brought on screen.
    @ObservationIgnored var workload = HomeReplaySeedWorkload()
    /// A replay is reading its batches (the feed is asynchronous; one at a time).
    @ObservationIgnored var feeding = false
    /// The virtual time of the trace's next batch, or `nil` when every batch was replayed.
    @ObservationIgnored var nextBatchAt: Int64?
    /// Batches (any, content-only resolves included) applied while a phase was measured, in the run.
    @ObservationIgnored var phaseBatches = 0
    /// The seed's first page is being shown: the trace replays only after the set-up, so every batch applied until
    /// the list shows rows is the first page's, not a change the trace brought.
    @ObservationIgnored var showingFirstPage = false
    let evaluator = DeviationEvaluator()

    init(configuration: HomeReplayConfiguration) {
      self.configuration = configuration
      report = SpikeRunReport(
        implementation: TimelineImplementation.collection.rawValue, scenario: Self.scenario, mode: Self.mode,
        timeScale: 1, interactive: configuration.interactive, fault: nil, plannedSeeds: configuration.seeds)
    }

    static let mode = "home-replay"
    static let scenario = "home"

    /// Starts the run once the screen is in a window.
    func attach(to window: UIWindow) {
      guard !started else { return }
      started = true
      probe.attach(to: window)
      probe.onFrame = { [weak self] link in self?.frame(link) }
      publish()
      Task { await run() }
    }

    // MARK: Run

    func run() async {
      _ = await wait(frames: 3)
      report.state = .running
      publish()
      for seed in configuration.seeds {
        await runSeed(seed)
      }
      source?.stop()
      report.currentSeed = nil
      report.currentStep = nil
      report.state = .done
      publish(writeFile: true)
    }

    func runSeed(_ seed: UInt64) async {
      let startTime = CACurrentMediaTime()
      report.currentSeed = seed
      report.currentStep = nil
      report.seeds.append(SpikeSeedReport(seed: seed))
      publish()
      batchSequence = 0
      workload = HomeReplaySeedWorkload()
      defer {
        feedRate = { 0 }
        updateSeed { $0.seconds = CACurrentMediaTime() - startTime }
        finishSeed()
        publish(writeFile: true)
      }
      if let error = await setUp(seed) {
        updateSeed { $0.setupError = error }
        return
      }
      guard let feed, let source else { return }
      let feeder = Task { await feedLoop(feed, into: source) }
      defer { feeder.cancel() }
      updateSeed { $0.plannedPhases = HomeReplayStep.all.map(\.kind) }
      for step in HomeReplayStep.all {
        // What the pill applies before a step is logged with that step, before its first sample.
        report.currentStep = step.index
        await showWaitingChanges(source)
        publish()
        let phase = await runStep(step, seed: seed, source: source)
        updateSeed { $0.phases.append(phase) }
      }
      await showWaitingChanges(source)
    }

    /// Reads the seed's trace, shows its first page and waits for the list.
    private func setUp(_ seed: UInt64) async -> String? {
      let url = URL(fileURLWithPath: configuration.traceDirectory, isDirectory: true)
        .appendingPathComponent(HomeReplayTrace.fileName(seed: seed))
      let feed: HomeReplayFeed
      do {
        let trace = try JSONDecoder().decode(HomeReplayTrace.self, from: Data(contentsOf: url))
        guard trace.seed == seed else { return "the trace for seed \(seed) holds seed \(trace.seed)" }
        feed = try HomeReplayFeed(trace.decoded())
      } catch {
        return "the trace for seed \(seed) could not be read: \(error)"
      }
      self.feed = feed
      virtualTime = 0
      nextBatchAt = await feed.nextBatchTime
      workload.traceBatches = feed.batchCount
      workload.duration = feed.duration
      let page: HomeStorePage
      do {
        page = try await feed.firstPage()
      } catch {
        return "the first page could not be read: \(error)"
      }
      let source = HomeTimelineSource(authors: Set(feed.authors), diagnosticsName: "home-replay-\(seed)")
      source.start(page.events, context: page.context, cut: page.cut)
      showingFirstPage = true
      defer { showingFirstPage = false }
      show(source)
      return await waitForList(source)
    }

    private func show(_ source: HomeTimelineSource) {
      self.source?.stop()
      _ = source.addApplyObserver { [weak self] batch in self?.batchApplied(batch) }
      probe.rowOrder = { [weak source] id in source?.index(of: id) }
      self.source = source
      generation += 1
      source.start()
    }

    /// Waits until the list has a measured viewport and shows rows. Freezes the run's viewport, at the navigation
    /// bar's bottom like the synthetic gate's.
    private func waitForList(_ source: HomeTimelineSource) async -> String? {
      let ready = await wait(timeout: 10) { [probe, weak self] in
        guard let self, self.listViewport.maxY > self.listViewport.minY, let window = probe.window,
          !source.rows.isEmpty
        else { return false }
        return !ProbeGeometry.rowObservations(in: window, viewport: self.listViewport, order: { _ in nil })
          .filter(\.visible).isEmpty
      }
      guard ready, let window = probe.window else { return "the list showed no rows within 10 s" }
      if let viewport {
        if abs(viewport.rulerY - listViewport.rulerY) > 0.5 {
          report.notes.append("ruler differs between seeds: \(viewport.rulerY) vs \(listViewport.rulerY)")
        }
      } else {
        if let expected = TimelineSpikeHarness.navigationBarBottom(in: window),
          abs(expected - Double(listViewport.rulerY)) > 0.5
        {
          return "the list's ruler \(listViewport.rulerY) is not at the navigation bar bottom \(expected)"
        }
        viewport = listViewport
        report.viewport = [Double(listViewport.rulerY), Double(listViewport.minY), Double(listViewport.maxY)]
      }
      // Two more frames: the geometry must be at rest.
      _ = await wait(frames: 2)
      return nil
    }

    // MARK: Feed

    /// Replays the trace frame by frame: each display frame, `feedRate()` frame steps of virtual time, and the batches
    /// due by then go to the source, which applies them in its next tick.
    private func feedLoop(_ feed: HomeReplayFeed, into source: HomeTimelineSource) async {
      while !Task.isCancelled {
        _ = await wait(frames: 1)
        let steps = feedRate()
        guard !Task.isCancelled, steps > 0, virtualTime < feed.duration else { continue }
        let target = min(virtualTime + Int64(steps) * HomeReplayTrace.frameStep, feed.duration)
        await replay(feed, through: target, into: source)
      }
    }

    /// Replays the batches due by `target`, and moves the virtual time there.
    func replay(_ feed: HomeReplayFeed, through target: Int64, into source: HomeTimelineSource) async {
      feeding = true
      defer { feeding = false }
      do {
        for batch in try await feed.batches(through: target) {
          source.receive(batch.events, context: batch.context)
        }
      } catch {
        workload.problems.append("the replay stopped at \(virtualTime) ms: \(error)")
        virtualTime = feed.duration
        return
      }
      virtualTime = max(virtualTime, target)
      workload.replayedBatches = await feed.replayed
      workload.virtualMilliseconds = virtualTime
      nextBatchAt = await feed.nextBatchTime
    }

    /// The pill's tap: the late changes waiting on screen (R11) apply now, compensated. Unmeasured, between phases.
    func showWaitingChanges(_ source: HomeTimelineSource) async {
      _ = await wait(timeout: 1) { [weak self] in !(self?.feeding ?? false) }
      let waiting = source.waitingLateCount
      guard waiting > 0 else { return }
      workload.waitedOnScreen += waiting
      source.showWaitingChanges()
      if !(await wait(timeout: 3) { source.waitingLateCount == 0 }) {
        workload.problems.append("\(source.waitingLateCount) waiting late changes did not apply when shown")
      }
      _ = await wait(timeout: 1) { [probe] in
        (probe.commitsSinceLayoutChange ?? .max) > TimelineSpikeHarness.quietCommits
      }
    }

    // MARK: Applied batches

    /// Every applied batch: tells the probe what changed in this frame, logs the workload (like the synthetic gate) and
    /// counts what the trace brought.
    private func batchApplied(_ batch: TimelineApplyBatch) {
      if batch.changesLayout { probe.noteLayoutChange(rows: batch.layoutChangedRows) }
      probe.noteBatchApplied(requests: batch.requestIDs)
      if probe.isPhaseActive { phaseBatches += 1 }
      count(batch)
      guard batch.changesLayout || !batch.requestIDs.isEmpty else { return }
      batchSequence += 1
      let entry = SpikeAppliedMutation(
        batch: batchSequence, frame: probe.updateIndex + 1, step: report.currentStep,
        sample: probe.isPhaseActive ? probe.activeSampleCount : nil, inserted: batch.insertedIDs.map(\.rawValue),
        removed: batch.removedIDs.map(\.rawValue),
        heightChanges: Dictionary(uniqueKeysWithValues: batch.heightChanges.map { ($0.key.rawValue, $0.value) }),
        scroll: Double(batch.scrollDelta), requests: batch.requestIDs)
      currentWorkload?.applied.append(entry)
      updateSeed { $0.appliedMutations.append(entry) }
      if let recorder = holdRecorder, !recorder.isClosed {
        recorder.note(batch, sequence: batchSequence, decelerating: source?.growthHold?.isDecelerating == true)
      }
    }

    /// What a batch applied, by kind (as the unit test workload counts it): the first page's rows on their own, then
    /// late inserts are the rows a late insert brought, appends the rows below every row the batch kept, top inserts
    /// the rest.
    private func count(_ batch: TimelineApplyBatch) {
      guard let source else { return }
      let gap = HomeTimelineSource.gapRowID
      if showingFirstPage {
        workload.firstPage += batch.insertedIDs.filter { $0 != gap }.count
        return
      }
      let late = batch.insertedIDs.filter { source.lateInsertedIDs.contains($0) }.count
      let inserted = Set(batch.insertedIDs)
      let below = batch.rowIDs.lastIndex { !inserted.contains($0) }.map { batch.rowIDs[($0 + 1)...] } ?? []
      let appended = batch.rowIDs.count == batch.insertedIDs.count ? 0 : below.filter { $0 != gap }.count
      workload.lateInserted += late
      workload.appended += appended
      workload.topInserted += batch.insertedIDs.filter { $0 != gap }.count - late - appended
      workload.removed += batch.removedIDs.filter { $0 != gap }.count
      workload.resolved += batch.updatedIDs.count
    }
  }

  // MARK: Frames, waiting and the report

  extension HomeReplayHarness {
    func frame(_ link: CADisplayLink) {
      now = link.timestamp
      var ready: [(FrameWaiter, Bool)] = []
      waiters.removeAll { waiter in
        let outcome = waiter.check(link.timestamp)
        guard outcome != .waiting else { return false }
        ready.append((waiter, outcome == .met))
        return true
      }
      for (waiter, result) in ready { waiter.continuation.resume(returning: result) }
    }

    /// Waits until `condition` holds (checked once per frame) or `timeout` seconds pass. Returns whether it held.
    func wait(timeout: Double, until condition: @escaping @MainActor () -> Bool) async -> Bool {
      let deadline = CACurrentMediaTime() + timeout
      return await withCheckedContinuation { continuation in
        waiters.append(
          FrameWaiter(
            check: { now in
              if condition() { return .met }
              return now >= deadline ? .timedOut : .waiting
            }, continuation: continuation))
      }
    }

    func wait(frames: Int) async -> Bool {
      var remaining = frames
      return await wait(timeout: .infinity) {
        remaining -= 1
        return remaining <= 0
      }
    }

    /// Waits (at most a second) until no layout change was tagged for more than `quietCommits` commits.
    func waitForQuiet() async {
      _ = await wait(timeout: 1) { [probe] in
        (probe.commitsSinceLayoutChange ?? .max) > TimelineSpikeHarness.quietCommits
      }
    }

    func updateSeed(_ change: (inout SpikeSeedReport) -> Void) {
      guard !report.seeds.isEmpty else { return }
      change(&report.seeds[report.seeds.count - 1])
    }

    /// The seed's verdict: its phases passed and its trace brought every kind of change on screen.
    private func finishSeed() {
      workload.requirements = [
        SpikeRequirement(
          name: "the whole trace replayed",
          met: workload.traceBatches > 0 && workload.replayedBatches == workload.traceBatches
            && workload.virtualMilliseconds >= workload.duration && workload.problems.isEmpty),
        SpikeRequirement(name: "top inserts applied", met: workload.topInserted > 0),
        SpikeRequirement(name: "late inserts applied", met: workload.lateInserted > 0),
        SpikeRequirement(name: "removals applied", met: workload.removed > 0),
        SpikeRequirement(name: "resolves applied", met: workload.resolved > 0),
        SpikeRequirement(
          name: "top inserts held during a fling and released at its end", met: workload.heldReleased > 0),
      ]
      let home = workload
      updateSeed { seed in
        seed.home = home
        seed.passed =
          seed.setupError == nil && seed.plannedPhases == HomeReplayStep.all.map(\.kind)
          && seed.phases.count == HomeReplayStep.all.count && seed.phases.allSatisfy { $0.status == .passed }
          && home.requirements.allSatisfy(\.met)
      }
    }

    func publish(writeFile: Bool = false) {
      report.observerOrder = probe.orderReport
      status = report.compact.json()
      if writeFile {
        SpikeReportWriter.write(
          report.json(pretty: true), name: configuration.reportName,
          copyDirectory: configuration.reportCopyDirectory)
      }
    }
  }

  /// What one seed's trace brought on screen in the home replay, and the requirements on it.
  struct HomeReplaySeedWorkload: Codable, Sendable {
    /// Batches in the trace, and those replayed.
    var traceBatches = 0
    var replayedBatches = 0
    /// Virtual milliseconds the trace covers, and those replayed.
    var duration: Int64 = 0
    var virtualMilliseconds: Int64 = 0
    /// Rows of the first page (shown before the trace replays), then rows the trace's batches applied, by kind.
    var firstPage = 0
    var topInserted = 0
    var lateInserted = 0
    var appended = 0
    var removed = 0
    var resolved = 0
    /// Late changes that waited on screen (R11) until they were shown between phases.
    var waitedOnScreen = 0
    /// Top inserts held during a fling's deceleration and released at its end.
    var heldReleased = 0
    var problems: [String] = []
    var requirements: [SpikeRequirement] = []
  }
#endif
