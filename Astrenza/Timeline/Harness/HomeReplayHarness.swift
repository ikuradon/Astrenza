import TimelineSources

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
    /// The seed's link pages and picture sizes, answered in virtual time.
    @ObservationIgnored var previews = HomeReplayPreviews()
    /// The media layout each row showed after the last batch that inserted or updated it with its frame's height in a
    /// column 100 pt wide, and per logged batch (by its sequence) the rows whose media box it grew.
    @ObservationIgnored var mediaLayouts: [TimelineRowID: (key: HomeMediaLayout, height: CGFloat)] = [:]
    @ObservationIgnored var mediaGrownBySequence: [Int: Set<String>] = [:]
    /// What each repost's row drew below its strip after the last batch that inserted or updated it, and per logged
    /// batch (by its sequence) the reposts whose drawn target it changed.
    @ObservationIgnored var repostLayouts: [TimelineRowID: HomeRepostLayout] = [:]
    @ObservationIgnored var repostGrownBySequence: [Int: Set<String>] = [:]
    /// A replay is reading its batches (the feed is asynchronous; one at a time).
    @ObservationIgnored var feeding = false
    /// The virtual time of the trace's next batch, or `nil` when every batch was replayed.
    @ObservationIgnored var nextBatchAt: Int64?
    /// Batches (any, content-only resolves included) applied while a phase was measured, in the run.
    @ObservationIgnored var phaseBatches = 0
    /// The seed's first page is being shown: the trace replays only after the set-up, so every batch applied until
    /// the list shows rows is the first page's, not a change the trace brought.
    @ObservationIgnored var showingFirstPage = false
    /// The first page shown is the relaunch's (the restore step).
    @ObservationIgnored var relaunching = false
    /// The gap step's evidence while its phase runs, and the rows of every post a gap load delivered.
    @ObservationIgnored var gapEvidence: SpikeGapLoadEvidence?
    @ObservationIgnored var fillPosts = Set<TimelineRowID>()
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
      previews = HomeReplayPreviews()
      mediaLayouts = [:]
      mediaGrownBySequence = [:]
      repostLayouts = [:]
      repostGrownBySequence = [:]
      fillPosts = []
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
        // What the pill applies before a step is logged with that step, before its first sample. The relaunch step
        // shows another source.
        report.currentStep = step.index
        let shown = self.source ?? source
        await showWaitingChanges(shown)
        publish()
        let phase = await runStep(step, seed: seed, source: shown)
        updateSeed { $0.phases.append(phase) }
      }
      await showWaitingChanges(self.source ?? source)
    }

    /// Reads the seed's trace, shows its first page and waits for the list.
    private func setUp(_ seed: UInt64) async -> String? {
      let feed: HomeReplayFeed
      switch HomeReplayFeed.open(seed: seed, directory: configuration.traceDirectory) {
      case .feed(let opened): feed = opened
      case .problem(let problem): return problem
      }
      self.feed = feed
      previews.lookedUp = feed.lookedUpIDs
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
      let source = HomeTimelineSource(
        authors: Set(feed.authors), diagnosticsName: "home-replay-\(seed)", host: .display())
      source.start(page.events, context: page.context, cut: page.cut)
      showingFirstPage = true
      defer { showingFirstPage = false }
      show(source)
      return await waitForList(source)
    }

    func show(_ source: HomeTimelineSource) {
      self.source?.stop()
      _ = source.addApplyObserver { [weak self] batch in self?.batchApplied(batch) }
      source.resolverFeed = previews
      previews.growsBox = Self.growsBox(in: source)
      previews.growsRepost = Self.growsRepost(in: source)
      deliverGapLoads(to: source)
      probe.rowOrder = { [weak source] id in source?.index(of: id) }
      self.source = source
      generation += 1
      source.start()
    }

    /// The relaunch: the list goes away (blank until the next source is shown).
    func hideList() {
      source?.stop()
      source = nil
      generation += 1
      listViewport = .zero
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
        let target = HomeReplayClock.advance(virtualTime, by: steps, upTo: feed.duration)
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
      // The sync's gaps as they were by then (the trace records them whenever they changed).
      if let gaps = feed.gapFrames.last(where: { $0.at > virtualTime && $0.at <= target })?.gaps {
        source.showGaps(gaps)
      }
      var answers = previews.due(by: target)
      // A fling's feed runs only in its coast: the parked answers arrive there, and the momentum holds their growth.
      if holdRecorder != nil {
        let coast = previews.coast()
        answers.results += coast.results
        answers.notes += coast.notes
      }
      if !answers.results.isEmpty { source.receive(resolved: answers.results) }
      if !answers.notes.isEmpty {
        do {
          if let batch = try await feed.lookUp(answers.notes) { source.receive(batch.events, context: batch.context) }
        } catch {
          workload.problems.append("a lookup's notes could not be stored at \(virtualTime) ms: \(error)")
        }
      }
      workload.previewsAnswered = previews.answered
      virtualTime = max(virtualTime, target)
      workload.replayedBatches = await feed.replayed
      workload.virtualMilliseconds = virtualTime
      nextBatchAt = await feed.nextBatchTime
    }

    /// The pill's tap: the late changes waiting on screen (R11) apply now, compensated, gap rows included (the pill
    /// counts no gap row). Unmeasured, between phases.
    func showWaitingChanges(_ source: HomeTimelineSource) async {
      _ = await wait(timeout: 1) { [weak self] in !(self?.feeding ?? false) }
      guard !source.changes.waitingLate.isEmpty else { return }
      workload.waitedOnScreen += source.waitingLateCount
      source.showWaitingChanges()
      if !(await wait(timeout: 3) { source.changes.waitingLate.isEmpty }) {
        workload.problems.append("\(source.changes.waitingLate.count) waiting late changes did not apply when shown")
      }
      _ = await wait(timeout: 1) { [probe] in
        (probe.commitsSinceLayoutChange ?? .max) > TimelineSpikeHarness.quietCommits
      }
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
          name: "link cards grew their rows, declared",
          met: workload.growths > workload.mediaGrowths + workload.repostGrowths),
        SpikeRequirement(name: "media boxes grew their rows, declared", met: workload.mediaGrowths > 0),
        SpikeRequirement(name: "repost targets grew their rows, declared", met: workload.repostGrowths > 0),
        SpikeRequirement(
          name: "a growth (link, media or repost) held during a fling and released at its end",
          met: workload.growthsHeld > 0),
        SpikeRequirement(
          name: "top inserts held during a fling and released at its end", met: workload.heldReleased > 0),
        SpikeRequirement(
          name: "every gap load of the trace delivered on a tap",
          met: workload.gapLoads > 0 && workload.gapLoads == feed?.fills.count),
        SpikeRequirement(name: "posts of a gap load applied", met: workload.filled > 0),
        SpikeRequirement(name: "the relaunch showed its first page", met: workload.restoredPage > 0),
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

#endif
