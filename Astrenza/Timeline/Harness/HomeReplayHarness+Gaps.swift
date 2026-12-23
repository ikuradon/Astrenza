import HomeTimeline
import TimelineSources

// Debug builds on the simulator only (decision 0002, M2b-6c): the real-data mode of the local gate.
#if DEBUG
  import HomeTimeline
  import QuartzCore
  import TimelineSpikeKit
  import UIKit

  /// What a gap step of the home replay did (UX-3): the gap row tapped, the range its tap asked for, the recorded load
  /// the replay delivered for that tap, the posts the load applied and the row after it. The strict checker re-derives
  /// the rest from the phase's dumped samples and the seed's workload log.
  struct SpikeGapLoadEvidence: Codable, Sendable {
    var rowID: String
    var lowerBound: Int64
    var upperBound: Int64
    /// The range the row's tap asked the sync for (`nil`: no tap reached the replay).
    var requested: [Int64]?
    /// The replay delivered the trace's load of this row for that tap.
    var delivered = false
    /// Rows of the posts the load applied.
    var filled: [String] = []
    /// Why the load failed or stalled (`HomeGapFailure`); `nil` when it loaded what it could.
    var failure: String?
    /// The sync reports no gap of this row after the load.
    var gapClosed = false
    /// The row at the phase end (`idle`, `loading`, `failed`, `loaded` or `removed`), and the reason a failed row shows.
    var rowAfter = "removed"
    var reason: String?
    /// Where the list lays out each post of `filled` at the phase end, on screen or not (`TimelineRowPlacement`), and
    /// the row they must all stay above: the gap row while it is shown, else the first row below the gap's range.
    var placements: [SpikeGapPlacement] = []
    var boundary: SpikeGapPlacement?

    init(rowID: TimelineRowID, range: ClosedRange<Int64>) {
      self.rowID = rowID.rawValue
      (lowerBound, upperBound) = (range.lowerBound, range.upperBound)
    }
  }

  /// A row's top minus the ruler in the list's layout (`TimelineAnchor.offset`), on screen or not.
  struct SpikeGapPlacement: Codable, Sendable {
    var rowID: String
    var top: Double
  }

  /// What a gap step expects of its load.
  enum HomeReplayGapOutcome: Sendable {
    /// The load applied posts, above the row when it stays, without a failure.
    case loaded
    /// The load stalled: the row stays, tappable, with its reason, and applied nothing.
    case failed
    /// The load ended without a failure and the gap closed: the row left, or (the last row) shows its range loaded.
    case closed

    var requirement: String {
      switch self {
      case .loaded: "the tapped gap row's load applied posts above it"
      case .failed: "the tapped gap row's stalled load left it tappable with its reason"
      case .closed: "the tapped gap row's load ended and its gap closed"
      }
    }

    func met(_ evidence: SpikeGapLoadEvidence, rows: [TimelineRowID]) -> Bool {
      switch self {
      case .loaded:
        let gap = rows.firstIndex { $0.rawValue == evidence.rowID }
        let above = evidence.filled.allSatisfy { id in
          guard let gap else { return true }
          return rows.firstIndex { $0.rawValue == id }.map { $0 < gap } ?? false
        }
        let row = evidence.gapClosed ? ["removed", "loaded"] : ["idle"]
        return evidence.failure == nil && !evidence.filled.isEmpty && above && row.contains(evidence.rowAfter)
      case .failed:
        return evidence.failure != nil && evidence.rowAfter == "failed" && !(evidence.reason ?? "").isEmpty
          && evidence.filled.isEmpty && !evidence.gapClosed
      case .closed:
        return evidence.failure == nil && evidence.gapClosed && ["removed", "loaded"].contains(evidence.rowAfter)
      }
    }
  }

  /// The gap loads and the relaunch of the home replay (decision 0002, UX-2 and UX-3).
  extension HomeReplayHarness {
    static let gapTapRequirement = "the gap row's tap asked for its range and the trace's load of it was delivered"
    static let restoreRequirement = "the relaunch read the saved post back from the store"
    /// Points the restored post's top sits above the ruler (a partly read post).
    static let restoreOffset = -10.0

    // MARK: Gap loads

    /// The source's taps on gap rows reach the replay: the trace's load of that row is delivered as the sync's fill
    /// delivers what it stored (`HomeReplayFeed.fill`), only for the first tap on the row of the gap step running. Any
    /// other tap (before the gap steps, on another row, a second tap) is refused: it is recorded as a problem and the
    /// row's load ends at once, so the row is tappable again; so is a load of a gap's older end.
    func deliverGapLoads(to source: HomeTimelineSource) {
      source.gapLoadRequested = { [weak self, weak source] id, range, end in
        guard let self, let source else { return }
        // The trace records the fill of the whole range, as the tap asks it; an older slice has no load in it.
        guard end == .newer else {
          self.refuse(id, on: source, because: "a load of \(id.rawValue)'s older end, which the trace does not hold")
          return
        }
        guard let evidence = self.gapEvidence, evidence.rowID == id.rawValue, evidence.requested == nil else {
          self.refuse(id, on: source, because: "a tap on \(id.rawValue) that no gap step asked for")
          return
        }
        self.gapEvidence?.requested = [range.lowerBound, range.upperBound]
        Task { await self.deliverGapLoad(id, range: range, to: source) }
      }
    }

    private func refuse(_ id: TimelineRowID, on source: HomeTimelineSource, because problem: String) {
      workload.problems.append(problem)
      source.gapLoadEnded(id, failure: "not delivered by the replay", gaps: source.reportedGaps)
    }

    private func deliverGapLoad(_ id: TimelineRowID, range: ClosedRange<Int64>, to source: HomeTimelineSource) async {
      guard let feed else { return }
      do {
        let fill: HomeReplayFill
        switch try await feed.fill(range: range) {
        case .delivered(let delivered): fill = delivered
        case .refused(let reason):
          refuse(id, on: source, because: "the tap on \(id.rawValue) got no load of the trace: \(reason)")
          return
        }
        fillPosts.formUnion(fill.batches.flatMap { $0.events.map { HomeTimelineSource.rowID($0.id) } })
        gapEvidence?.delivered = true
        gapEvidence?.failure = fill.failure?.rawValue
        gapEvidence?.gapClosed = !fill.gapsAfter.contains { $0.lowerBound == range.lowerBound }
        workload.gapLoads += 1
        source.receiveReplayed(fill, for: id)
      } catch {
        refuse(id, on: source, because: "the load of \(id.rawValue) could not be read: \(error)")
      }
    }

    /// A gap step: the gap row of the trace's load `index` shows below the post being read, and the reader taps it
    /// while resting. The pinned top anchor must stay within 1 pt while the load applies; the load must end as
    /// `outcome` says.
    func runGapLoad(
      _ step: HomeReplayStep, seed: UInt64, load index: Int, outcome: HomeReplayGapOutcome
    ) async -> SpikePhaseReport {
      guard let viewport, let feed, let source else { return failedPhase(step, reason: "no viewport") }
      guard index < feed.fills.count else {
        return failedPhase(step, reason: "the trace recorded no gap load \(index)")
      }
      let range = feed.fills[index].range
      let id = source.gapRowID(lowerBound: range.lowerBound)
      guard await bringOnScreen(id, source: source, gaps: feed.fills[index].gaps) else {
        return failedPhase(step, reason: "gap row \(id.rawValue) is not shown")
      }
      probe.beginPhase(
        ProbePhaseSpec(stepIndex: step.index, kind: step.kind, checksSecondaryAnchor: false, viewport: viewport))
      let phaseWorkload = PhaseWorkload(step: step.index)
      currentWorkload = phaseWorkload
      defer {
        currentWorkload = nil
        gapEvidence = nil
      }
      guard await wait(timeout: 3, until: { [probe] in probe.activeSampleCount > 0 }) else {
        return await finishPhase(step, seed: seed, startTime: now, workload: phaseWorkload)
      }
      let startTime = now
      gapEvidence = SpikeGapLoadEvidence(rowID: id, range: range)
      source.loadGap(id)
      let ended = await wait(timeout: 10) { [weak self] in
        guard let self, self.gapEvidence?.requested != nil else { return false }
        return source.loadingGaps[range.lowerBound] == nil && source.finishingGapLoads.isEmpty && !self.feeding
      }
      await waitForQuiet()
      _ = await wait(frames: 2)
      var evidence = gapEvidence ?? SpikeGapLoadEvidence(rowID: id, range: range)
      (evidence.rowAfter, evidence.reason) = Self.gapRowState(source.row(id))
      (evidence.placements, evidence.boundary) = Self.placements(
        of: evidence.filled, gap: id, lowerBound: range.lowerBound, source: source)
      if !ended { phaseWorkload.inconclusive.append("the load of \(id.rawValue) did not end within 10 s") }
      let rows = source.rowIDs
      phaseWorkload.require(Self.gapTapRequirement) { [evidence] _ in
        evidence.requested == [range.lowerBound, range.upperBound] && evidence.delivered
      }
      phaseWorkload.require(outcome.requirement) { [evidence] _ in outcome.met(evidence, rows: rows) }
      var phase = await finishPhase(step, seed: seed, startTime: startTime, workload: phaseWorkload)
      phase.gapLoad = evidence
      return phase
    }

    /// Unmeasured: the sync reports the gaps it had at the load, the gap row shows (what waits on screen is shown, as
    /// the pill's tap shows it) and a jump puts it three quarters down the list, below the posts being read.
    private func bringOnScreen(
      _ id: TimelineRowID, source: HomeTimelineSource, gaps: [ClosedRange<Int64>]
    ) async -> Bool {
      guard let viewport else { return false }
      source.showGaps(gaps)
      _ = await wait(frames: 2)
      await showWaitingChanges(source)
      guard source.index(of: id) != nil else { return false }
      await jump(to: TimelineAnchor(rowID: id, offset: (viewport.maxY - viewport.rulerY) * 3 / 4), source: source)
      return true
    }

    /// Unmeasured: a jump (it holds nothing) puts `anchor` in place; past the end of the content, the list rests at its
    /// end, as a scroll would leave it.
    func jump(to anchor: TimelineAnchor, source: HomeTimelineSource) async {
      source.requestRestore(anchor, holdsPosition: false)
      _ = await wait(timeout: 2) { source.pendingRestore == nil }
      _ = await wait(frames: 2)
      if let window = probe.window, let viewport,
        let scrollView = ProbeGeometry.listScrollView(in: window, viewport: viewport)
      {
        let insets = scrollView.adjustedContentInset
        let end = max(-insets.top, scrollView.contentSize.height + insets.bottom - scrollView.bounds.height)
        if scrollView.contentOffset.y > end {
          scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: end), animated: false)
        }
      }
      await waitForQuiet()
      _ = await wait(frames: 3)
    }

    /// Where the list lays out the posts of a load now, on screen or not, and the row they must stay above: the gap row
    /// while it is shown, else the first row below the gap's range (a post older than its lower bound, the row of an
    /// older gap, or the window's end).
    static func placements(
      of filled: [String], gap: TimelineRowID, lowerBound: Int64, source: HomeTimelineSource
    ) -> ([SpikeGapPlacement], SpikeGapPlacement?) {
      guard let layout = source.rowPlacement else { return ([], nil) }
      let place = { (id: TimelineRowID) in
        layout.rulerOffset(of: id).map { SpikeGapPlacement(rowID: id.rawValue, top: Double($0)) }
      }
      let boundary =
        source.index(of: gap) != nil
        ? gap
        : source.rowIDs.first { id in
          if let post = source.post(id) { return post.createdAt < lowerBound }
          return id == HomeTimelineSource.gapRowID || (HomeGap.lowerBound(of: id).map { $0 < lowerBound } ?? false)
        }
      return (filled.compactMap { place(TimelineRowID($0)) }, boundary.flatMap(place))
    }

    /// A gap row's state for the evidence: its load, and the reason it shows when its load failed.
    static func gapRowState(_ row: TimelineRowModel?) -> (String, String?) {
      guard case .homeGap(let gap) = row?.content else { return ("removed", nil) }
      switch gap.load {
      case .idle: return ("idle", nil)
      case .loading: return ("loading", nil)
      case .failed(let reason): return ("failed", reason)
      case .loaded: return ("loaded", nil)
      case .unreachable(let count), .relaysUnreachable(let count): return ("unreachable", "\(count)")
      }
    }

    // MARK: Counts

    /// What a batch applied, by kind (as the unit test workload counts it), gap rows apart: the first page's rows and
    /// the relaunch's on their own, then the posts a scan read delivered, the posts a gap load delivered, late inserts
    /// the rows a late insert brought, appends the rows below every row the batch kept, top inserts the rest.
    func count(_ batch: TimelineApplyBatch) {
      guard let source else { return }
      let newPosts = batch.insertedIDs.filter { !Self.isGapRow($0) }
      if showingFirstPage {
        if relaunching { workload.restoredPage += newPosts.count } else { workload.firstPage += newPosts.count }
        return
      }
      let scanned = newPosts.filter { scanPosts.contains($0) }
      scanEvidence?.filled += scanned.map(\.rawValue)
      workload.scanned += scanned.count
      let posts = newPosts.filter { !scanPosts.contains($0) }
      let filled = posts.filter { fillPosts.contains($0) }
      gapEvidence?.filled += filled.map(\.rawValue)
      let late = posts.filter { source.lateInsertedIDs.contains($0) && !fillPosts.contains($0) }.count
      let inserted = Set(batch.insertedIDs)
      let below = batch.rowIDs.lastIndex { !inserted.contains($0) }.map { batch.rowIDs[($0 + 1)...] } ?? []
      let appended =
        batch.rowIDs.count == batch.insertedIDs.count
        ? 0 : below.filter { !Self.isGapRow($0) && !fillPosts.contains($0) && !scanPosts.contains($0) }.count
      workload.filled += filled.count
      workload.lateInserted += late
      workload.appended += appended
      workload.topInserted += posts.count - filled.count - late - appended
      workload.removed += batch.removedIDs.filter { !Self.isGapRow($0) }.count
      workload.resolved += batch.updatedIDs.count
      workload.growths += batch.heightChanges.keys.filter { !Self.isGapRow($0) }.count
    }

    /// The row that closes the window, a gap row the sync reported, or the scan row: not a post.
    static func isGapRow(_ id: TimelineRowID) -> Bool {
      id == HomeTimelineSource.gapRowID || HomeGap.lowerBound(of: id) != nil || id == HomeTimelineSource.scanRowID
    }

    // MARK: Relaunch

    /// The in-process relaunch (UX-2): the reader rests on a post in the middle of the list, partly read; the position
    /// the app saves is checkpointed as the probe sees it; the list goes away, the trace's relaunch notes are stored
    /// (more posts above the saved one than the window reads), and a new source shows the window a launch reads with
    /// that position, from the same store, with its scan row. Judged like the synthetic gate's cold restore: every
    /// presented sample shows the saved post at its ruler plus the checkpoint's offset.
    func runRelaunch(_ step: HomeReplayStep, seed: UInt64) async -> SpikePhaseReport {
      guard let viewport, let feed, let old = source, let window = probe.window else {
        return failedPhase(step, reason: "no viewport")
      }
      let posts = old.rowIDs.filter { old.post($0) != nil }
      guard !posts.isEmpty else { return failedPhase(step, reason: "no post to read") }
      await jump(to: TimelineAnchor(rowID: posts[posts.count / 2], offset: Self.restoreOffset), source: old)
      // The reader rests: the rows measured around the new position settle before the position is saved.
      _ = await wait(frames: 30)
      guard let saved = old.savedPosition else { return failedPhase(step, reason: "no reading position to save") }
      let row = HomeTimelineSource.rowID(saved.post)
      let shown = ProbeGeometry.rowObservations(in: window, viewport: viewport, order: { _ in nil })
        .first { $0.rowID == row && $0.visible }
      guard let shown else { return failedPhase(step, reason: "the saved post \(row.rawValue) is not on screen") }
      let offset = shown.minY - Double(viewport.rulerY)
      updateSeed { $0.checkpoint = SpikeCheckpointSummary(rowID: row, offset: offset, rulerY: Double(viewport.rulerY)) }
      let gaps = feed.fills.last?.gapsAfter ?? feed.gapFrames.last?.gaps ?? []
      hideList()
      _ = await wait(frames: 3)
      let launch: (window: HomeStoreWindow, restore: HomeRestore?)
      do {
        launch = try await feed.restoringWindow(saved)
      } catch {
        return failedPhase(step, reason: "the relaunch's window could not be read: \(error)")
      }
      let relaunched = HomeTimelineSource(
        authors: Set(feed.authors), diagnosticsName: "home-replay-\(seed)-relaunch", host: .display())
      // As `HomeTimelineModel`: the sync's gaps are known before the first page applies, then the restore.
      relaunched.showGaps(gaps)
      relaunched.start(launch.window)
      if let restore = launch.restore { relaunched.restore(restore) }
      let phase = await measureRelaunch(step, seed: seed, source: relaunched, checkpoint: (row, offset)) {
        [launch] _ in
        launch.restore?.order != nil
      }
      workload.relaunchScanRow = relaunched.index(of: HomeTimelineSource.scanRowID) != nil
      return phase
    }

    private func measureRelaunch(
      _ step: HomeReplayStep, seed: UInt64, source relaunched: HomeTimelineSource,
      checkpoint: (row: TimelineRowID, offset: Double), readBack: @escaping @MainActor (ProbePhaseRecord) -> Bool
    ) async -> SpikePhaseReport {
      guard let viewport else { return failedPhase(step, reason: "no viewport") }
      let (row, offset) = checkpoint
      let phaseWorkload = PhaseWorkload(step: step.index)
      phaseWorkload.require(Self.restoreRequirement, readBack)
      currentWorkload = phaseWorkload
      probe.listViewport = { [weak self] in self?.listViewport }
      relaunching = true
      showingFirstPage = true
      defer {
        currentWorkload = nil
        probe.listViewport = nil
        relaunching = false
        showingFirstPage = false
      }
      probe.beginPhase(
        ProbePhaseSpec(
          stepIndex: step.index, kind: .relaunchRestore, checksSecondaryAnchor: false, viewport: viewport,
          pinnedTopID: row))
      let startTime = now
      show(relaunched)
      // Duration and a minimum number of presented frames, as the synthetic gate's restore.
      var frames = 0
      _ = await wait(timeout: 10) { [weak self] in
        guard let self else { return true }
        frames += 1
        return self.now - startTime >= step.duration && frames >= TimelineSpikeHarness.minimumRestoreFrames
          && self.listViewport.maxY > self.listViewport.minY
      }
      return await finishPhase(
        step, seed: seed, startTime: startTime, workload: phaseWorkload,
        saved: (minY: Double(viewport.rulerY) + offset, offset: offset))
    }
  }
#endif
