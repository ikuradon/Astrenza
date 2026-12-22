import TimelineSources

// Debug builds on the simulator only (decision 0005, "The window's shape"): the real-data mode of the local gate.
#if DEBUG
  import HomeTimeline
  import QuartzCore
  import TimelineSpikeKit
  import UIKit

  /// A load-row tap as the list decided it (`TimelineLoadTap`): the row's layout frame and the area between the insets
  /// at the tap, in layout points, the end the list picked from them, the time of the source's tick that handled the
  /// tap, and the tap token the list created for it (`null` for none: the key is always written, so the strict checker
  /// tells a report with tokens from one recorded before them). The strict checker derives the end again from the
  /// frames (`spike-rejudge --load-ends`).
  struct SpikeLoadTap: Codable, Sendable {
    var rowID: String
    var end: String
    var rowMinY: Double
    var rowHeight: Double
    var viewportMinY: Double
    var viewportMaxY: Double
    var tickTime: Double
    var token: Int?

    init(_ tap: TimelineLoadTap, tickTime: Double) {
      rowID = tap.rowID.rawValue
      end = tap.end.rawValue
      (rowMinY, rowHeight) = (tap.rowMinY, tap.rowHeight)
      (viewportMinY, viewportMaxY) = (tap.viewportMinY, tap.viewportMaxY)
      self.tickTime = tickTime
      token = tap.token
    }

    private enum CodingKeys: String, CodingKey {
      case rowID, end, rowMinY, rowHeight, viewportMinY, viewportMaxY, tickTime, token
    }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(rowID, forKey: .rowID)
      try container.encode(end, forKey: .end)
      try container.encode(rowMinY, forKey: .rowMinY)
      try container.encode(rowHeight, forKey: .rowHeight)
      try container.encode(viewportMinY, forKey: .viewportMinY)
      try container.encode(viewportMaxY, forKey: .viewportMaxY)
      try container.encode(tickTime, forKey: .tickTime)
      try container.encode(token, forKey: .token)
    }
  }

  /// Where a scan step put the scan row: the row right below it then.
  struct HomeReplayScanPlace {
    let neighbour: TimelineRowID?
  }

  /// What a scan step's read applied: the posts, the end the tap loaded, and the scan row after it (`idle`, `loading`,
  /// `failed` or `removed`). The strict checker re-derives the rest from the phase's samples and the workload log.
  struct SpikeScanLoadEvidence: Codable, Sendable {
    var end: String
    var filled: [String] = []
    var rowAfter = "removed"
  }

  /// The scan row of the relaunched list (decision 0005, "The window's shape"): its reads from the replay's store, and
  /// a tap on it from each half of the list.
  extension HomeReplayHarness {
    static let scanRequirement = "the scan row's tap loaded posts at the end its place names"
    /// Where a scan step puts the scan row's top, as fractions of the list's height below the ruler, tried in order
    /// until the row's place names the step's end and the row is not the top anchor.
    static let scanPlaces: [HomeLoadEnd: [Double]] = [.newer: [0.75, 0.65, 0.85], .older: [0.3, 0.2, 0.4]]

    /// The source's scan reads and span counts are read from the replay's store, as the app's feed reads them; every
    /// load-row tap is recorded with its frames for the phase being measured.
    func deliverScanLoads(to source: HomeTimelineSource) {
      source.scanLoadRequested = { [weak self, weak source] request in
        guard let self, let feed = self.feed else { return }
        Task {
          do {
            let read = try await feed.scan(request)
            self.scanPosts.formUnion(read.page.map { HomeTimelineSource.rowID($0.id) })
            self.answerScanRead { source?.scanLoaded(read) }
          } catch {
            self.workload.problems.append("the scan row's read failed: \(error)")
            source?.scanFailed("not read by the replay")
          }
        }
      }
      source.spanCountsRequested = { [weak self, weak source] request in
        guard let feed = self?.feed else { return }
        Task {
          guard let counts = try? await feed.spanCounts(request) else { return }
          source?.spanCounted(counts, for: request)
        }
      }
      source.loadRowTapHeard = { [weak self] tap, time in
        self?.loadTaps.append(SpikeLoadTap(tap, tickTime: time))
      }
      recordTapTokens(of: source)
    }

    /// A scan step: the scan row stands where its place names `end` (the lower half of the list for the newer end, the
    /// upper half for the older end), below the top anchor, and the reader taps it at rest through the list's own
    /// tap (`CollectionTimelineController.loadRowTapped`), which picks the end from the row's frame. An older end's
    /// read waits for scripted ticks (`runScriptedTicks`). The pinned top anchor must stay within 1 pt while the read
    /// applies: the R6 anchor, or for `exception` (the upper-half exception) the row right below the scan row, which
    /// must show; the posts land above the row for the newer end, below it for the older end.
    func runScanLoad(
      _ step: HomeReplayStep, seed: UInt64, end: HomeLoadEnd, tap: HomeReplayScanTap
    ) async -> SpikePhaseReport {
      let id = HomeTimelineSource.scanRowID
      guard let viewport, let source, let window = probe.window else { return failedPhase(step, reason: "no viewport") }
      guard source.index(of: id) != nil else {
        return failedPhase(step, reason: "the relaunched list shows no scan row")
      }
      let (place, problem) = await placeForTap(tap, end: end, source: source, window: window, viewport: viewport)
      guard let place else { return failedPhase(step, reason: problem) }
      let pinned = tap == .exception ? place.neighbour : nil
      var spec = ProbePhaseSpec(
        stepIndex: step.index, kind: step.kind, checksSecondaryAnchor: false, viewport: viewport, pinnedTopID: pinned)
      if tap != .plain, let shown = ProbeGeometry.listScrollView(in: window, viewport: viewport) {
        // A change of the list's insets ends a tap token, so the samples show whether there was one.
        spec.listArea = { [weak shown] in shown.flatMap { Self.listArea($0) } }
      }
      probe.beginPhase(spec)
      let phaseWorkload = PhaseWorkload(step: step.index)
      currentWorkload = phaseWorkload
      beginScanEvidence(end: end, tap: tap)
      defer { endScanEvidence() }
      guard await wait(timeout: 3, until: { [probe] in probe.activeSampleCount > 0 }) else {
        return await finishPhase(step, seed: seed, startTime: now, workload: phaseWorkload)
      }
      let startTime = now
      guard
        let list = ProbeGeometry.listScrollView(in: window, viewport: viewport)?.delegate
          as? CollectionTimelineController
      else {
        return failedPhase(step, reason: "no list to tap")
      }
      let ended = await tapScanRow(list, tap: tap, source: source)
      var evidence = scanEvidence ?? SpikeScanLoadEvidence(end: end.rawValue)
      evidence.rowAfter = Self.scanRowState(source.row(id))
      if !ended { phaseWorkload.inconclusive.append("the scan row's read did not apply within 10 s") }
      let taps = loadTaps
      let rows = source.rowIDs
      phaseWorkload.require(Self.scanRequirement) { [evidence] _ in
        Self.scanLanded(evidence, taps: taps, end: end, rows: rows)
      }
      requireTokens(tap, neighbour: pinned, in: phaseWorkload)
      var phase = await finishPhase(step, seed: seed, startTime: startTime, workload: phaseWorkload)
      phase.scanLoad = evidence
      phase.loadTaps = taps
      phase.tapTokens = tokens.record
      return phase
    }

    /// The scan row placed for the step's tap, or why it is not. For `exception`, the row's lower neighbour shows and every
    /// post is read: the unread badge is tapped before (`readEveryPost`), and the reading position the placement reported
    /// left it so (`unreadProblem`).
    private func placeForTap(
      _ tap: HomeReplayScanTap, end: HomeLoadEnd, source: HomeTimelineSource, window: UIWindow,
      viewport: TimelineViewport
    ) async -> (place: HomeReplayScanPlace?, problem: String) {
      let excepts = tap == .exception
      if excepts, let problem = await readEveryPost(of: source, in: window, viewport: viewport) {
        return (nil, problem)
      }
      let found = await placeScanRow(
        for: end, showingNeighbour: excepts, source: source, window: window, viewport: viewport)
      guard let place = found else { return (nil, "the scan row found no place that loads the \(end.rawValue) end") }
      if excepts, let problem = Self.unreadProblem(of: source, keeping: place.neighbour) { return (nil, problem) }
      return (place, "")
    }

    /// The scan step's evidence, taps and tap tokens start empty; an older end's reads wait for scripted ticks.
    private func beginScanEvidence(end: HomeLoadEnd, tap: HomeReplayScanTap) {
      loadTaps = []
      scanEvidence = SpikeScanLoadEvidence(end: end.rawValue)
      tokens.record = SpikeTapTokenRecord()
      tokens.holdsReads = tap != .plain
    }

    private func endScanEvidence() {
      currentWorkload = nil
      scanEvidence = nil
      loadTaps = []
      tokens.record = nil
      releaseScanReads()
    }

    /// The reader's tap on the scan row through the list, the step's scripted ticks, then frames until the read
    /// applied and the list is quiet; whether the read applied within 10 s.
    private func tapScanRow(
      _ list: CollectionTimelineController, tap: HomeReplayScanTap, source: HomeTimelineSource
    ) async -> Bool {
      let id = HomeTimelineSource.scanRowID
      list.loadRowTapped(id)
      if let scrollView = list.collectionView { await runScriptedTicks(tap, list: scrollView) }
      releaseScanReads()
      let ended = await wait(timeout: 10) { [weak self] in
        guard let self, case .homeScan(let scan)? = source.row(id)?.content else { return true }
        return scan.load != .loading && !(self.scanEvidence?.filled.isEmpty ?? true)
      }
      await waitForQuiet()
      _ = await wait(frames: 2)
      return ended
    }

    /// Whether the step's one tap was on the scan row and loaded `end`, and the posts it applied lie on that side of
    /// the row in the list's order (above it for the newer end, below it for the older end), or the row left.
    static func scanLanded(
      _ evidence: SpikeScanLoadEvidence, taps: [SpikeLoadTap], end: HomeLoadEnd, rows: [TimelineRowID]
    ) -> Bool {
      guard taps.count == 1, taps[0].rowID == HomeTimelineSource.scanRowID.rawValue, taps[0].end == end.rawValue,
        !evidence.filled.isEmpty
      else { return false }
      guard let row = rows.firstIndex(of: HomeTimelineSource.scanRowID) else { return true }
      return evidence.filled.allSatisfy { id in
        guard let index = rows.firstIndex(of: TimelineRowID(id)) else { return false }
        return end == .newer ? index < row : index > row
      }
    }

    /// Unmeasured: a jump puts the scan row's top at a fraction of the list's height below the ruler, the first of
    /// `scanPlaces` where its midpoint is in the half that names `end` and the top anchor (R6, `AnchorPicker`) is not
    /// the row, and with `showingNeighbour` the row right below it shows; `nil` when none is.
    private func placeScanRow(
      for end: HomeLoadEnd, showingNeighbour: Bool, source: HomeTimelineSource, window: UIWindow,
      viewport: TimelineViewport
    ) async -> HomeReplayScanPlace? {
      let id = HomeTimelineSource.scanRowID
      let height = Double(viewport.maxY - viewport.rulerY)
      for fraction in Self.scanPlaces[end] ?? [] {
        await jump(to: TimelineAnchor(rowID: id, offset: height * fraction), source: source)
        let rows = ProbeGeometry.rowObservations(in: window, viewport: viewport, order: { _ in nil })
        guard let shown = rows.first(where: { $0.rowID == id && $0.visible }) else { continue }
        let frame = RowFrame(rowID: id, minY: shown.minY, height: shown.height)
        let area = ProbeViewport(minY: Double(viewport.rulerY), maxY: Double(viewport.maxY))
        let picked = AnchorPicker.topAnchor(
          rows: rows.map { RowFrame(rowID: $0.rowID, minY: $0.minY, height: $0.height) },
          rulerY: Double(viewport.rulerY), bottomY: Double(viewport.maxY))
        let wanted: LoadEnd = end == .newer ? .newer : .older
        guard LoadEnd.at(row: frame, viewport: area) == wanted, picked?.frame.rowID != id else { continue }
        let neighbour = source.index(of: id).flatMap { $0 + 1 < source.rowIDs.count ? source.rowIDs[$0 + 1] : nil }
        if !showingNeighbour || rows.contains(where: { $0.rowID == neighbour && $0.visible }) {
          return HomeReplayScanPlace(neighbour: neighbour)
        }
      }
      return nil
    }

    /// The scan row's state for the evidence.
    static func scanRowState(_ row: TimelineRowModel?) -> String {
      guard case .homeScan(let scan) = row?.content else { return "removed" }
      switch scan.load {
      case .idle: return "idle"
      case .loading: return "loading"
      case .failed: return "failed"
      }
    }

    func failedPhase(_ step: HomeReplayStep, reason: String) -> SpikePhaseReport {
      var phase = SpikePhaseReport(stepIndex: step.index, kind: step.kind)
      phase.status = .failed
      phase.failures = [reason]
      return phase
    }
  }
#endif
