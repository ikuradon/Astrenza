import TimelineSources

// Debug builds on the simulator only (decision 0005, "The window's shape"): the real-data mode of the local gate.
#if DEBUG
  import HomeTimeline
  import QuartzCore
  import TimelineSpikeKit
  import UIKit

  /// A load-row tap as the list decided it (`TimelineLoadTap`): the row's layout frame and the area between the insets
  /// at the tap, in layout points, the end the list picked from them, and the time of the source's tick that handled
  /// the tap. The strict checker derives the end again from the frames (`spike-rejudge --load-ends`).
  struct SpikeLoadTap: Codable, Sendable {
    var rowID: String
    var end: String
    var rowMinY: Double
    var rowHeight: Double
    var viewportMinY: Double
    var viewportMaxY: Double
    var tickTime: Double

    init(_ tap: TimelineLoadTap, tickTime: Double) {
      rowID = tap.rowID.rawValue
      end = tap.end.rawValue
      (rowMinY, rowHeight) = (tap.rowMinY, tap.rowHeight)
      (viewportMinY, viewportMaxY) = (tap.viewportMinY, tap.viewportMaxY)
      self.tickTime = tickTime
    }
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
            source?.scanLoaded(read)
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
    }

    /// A scan step: the scan row stands where its place names `end` (the lower half of the list for the newer end, the
    /// upper half for the older end), below the top anchor, and the reader taps it at rest through the list's own
    /// tap (`CollectionTimelineController.loadRowTapped`), which picks the end from the row's frame. The pinned top
    /// anchor must stay within 1 pt while the read applies; its posts land above the row for the newer end, below it
    /// for the older end.
    func runScanLoad(_ step: HomeReplayStep, seed: UInt64, end: HomeLoadEnd) async -> SpikePhaseReport {
      let id = HomeTimelineSource.scanRowID
      guard let viewport, let source, let window = probe.window else { return failedPhase(step, reason: "no viewport") }
      guard source.index(of: id) != nil else {
        return failedPhase(step, reason: "the relaunched list shows no scan row")
      }
      guard await placeScanRow(for: end, source: source, window: window, viewport: viewport) else {
        return failedPhase(step, reason: "the scan row found no place that loads the \(end.rawValue) end")
      }
      probe.beginPhase(
        ProbePhaseSpec(stepIndex: step.index, kind: step.kind, checksSecondaryAnchor: false, viewport: viewport))
      let phaseWorkload = PhaseWorkload(step: step.index)
      currentWorkload = phaseWorkload
      loadTaps = []
      scanEvidence = SpikeScanLoadEvidence(end: end.rawValue)
      defer {
        currentWorkload = nil
        scanEvidence = nil
        loadTaps = []
      }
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
      list.loadRowTapped(id)
      let ended = await wait(timeout: 10) { [weak self] in
        guard let self, case .homeScan(let scan)? = source.row(id)?.content else { return true }
        return scan.load != .loading && !(self.scanEvidence?.filled.isEmpty ?? true)
      }
      await waitForQuiet()
      _ = await wait(frames: 2)
      var evidence = scanEvidence ?? SpikeScanLoadEvidence(end: end.rawValue)
      evidence.rowAfter = Self.scanRowState(source.row(id))
      if !ended { phaseWorkload.inconclusive.append("the scan row's read did not apply within 10 s") }
      let taps = loadTaps
      let rows = source.rowIDs
      phaseWorkload.require(Self.scanRequirement) { [evidence] _ in
        Self.scanLanded(evidence, taps: taps, end: end, rows: rows)
      }
      var phase = await finishPhase(step, seed: seed, startTime: startTime, workload: phaseWorkload)
      phase.scanLoad = evidence
      phase.loadTaps = taps
      return phase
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
    /// the row. False when none is.
    private func placeScanRow(
      for end: HomeLoadEnd, source: HomeTimelineSource, window: UIWindow, viewport: TimelineViewport
    ) async -> Bool {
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
        if LoadEnd.at(row: frame, viewport: area) == wanted, picked?.frame.rowID != id { return true }
      }
      return false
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
