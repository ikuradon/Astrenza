import TimelineSources

// Debug builds on the simulator only (decision 0002, "Gap load, Anchoring"): the real-data mode of the local gate.
#if DEBUG
  import CoreGraphics
  import HomeTimeline
  import TimelineSpikeKit
  import UIKit

  /// How a scan step's older-end tap goes on after the tap, while its read waits for scripted ticks.
  enum HomeReplayScanTap: Sendable {
    /// The read answers when it is ready (the newer end's step).
    case plain
    /// An inset change ends the tap's token before the read answers: the fill takes the usual rule.
    case tokenEnded
    /// Nothing happens before the read answers: the fill takes the upper-half exception.
    case exception
  }

  /// A tap token the list ended, with why (`TapTokenEnd`), at the source's tick time.
  struct SpikeTapTokenEnd: Codable, Sendable {
    let token: Int
    let reason: String
    let tickTime: Double
  }

  /// Where a token's fill left the post that held the top before it (the R6 anchor of the frame before) and the row the
  /// list kept, each as its top minus the ruler in the list's layout before and after the batch, and what the fill
  /// added between them, from the heights of the rows its batch names (`HomeReplayTokenState.Before.added(from:to:after:)`).
  struct SpikeTapTokenLayout: Codable, Sendable {
    let anchor: String
    let anchorBefore: Double
    let anchorAfter: Double
    let keptBefore: Double
    let keptAfter: Double
    let fillHeight: Double
  }

  /// The fill of a token the list applied, at the source's tick time: the row it kept, whether by the upper-half
  /// exception, why under the usual rule (`TapTokenUsual`), and the layout around it.
  struct SpikeTapTokenFill: Codable, Sendable {
    let token: Int
    let tickTime: Double
    let kept: String?
    let exception: Bool
    let usual: String?
    var layout: SpikeTapTokenLayout?
  }

  /// A scan step's tap tokens: every end and every fill the source heard while the phase ran.
  struct SpikeTapTokenRecord: Codable, Sendable {
    var ends: [SpikeTapTokenEnd] = []
    var fills: [SpikeTapTokenFill] = []
  }

  /// The tap-token side of the home replay: the record of the scan step running, the scan reads waiting for the
  /// step's scripted ticks, and the layout the list had before the batch carrying a token.
  struct HomeReplayTokenState {
    /// The rows of the list's layout at one moment, in order, with their heights.
    struct Rows {
      let ids: [TimelineRowID]
      let heights: [CGFloat]

      /// The heights of the rows from `anchor` to the one right above `kept`; `nil` unless both are rows in that order.
      func heights(from anchor: TimelineRowID, to kept: TimelineRowID) -> [TimelineRowID: CGFloat]? {
        guard heights.count == ids.count, let first = ids.firstIndex(of: anchor), let last = ids.firstIndex(of: kept),
          first < last
        else { return nil }
        return Dictionary(uniqueKeysWithValues: zip(ids[first..<last], heights[first..<last]))
      }
    }

    /// The list before a batch that carries a tap token: the batch, the R6 anchor, each row's top minus the ruler, and
    /// the rows.
    struct Before {
      let batch: TimelineApplyBatch
      let anchor: TimelineRowID?
      let offsets: [TimelineRowID: CGFloat]
      let rows: Rows

      /// What the batch added between the tops of `anchor` and `kept`: the heights of the rows it inserted there, less
      /// those of the rows it removed there, plus what the tapped row grew. Never the distance between the two rows: that
      /// is what this is compared with, so a row between them that changed without being part of the fill shows.
      func added(from anchor: TimelineRowID, to kept: TimelineRowID, after: Rows) -> CGFloat? {
        guard let old = rows.heights(from: anchor, to: kept), let new = after.heights(from: anchor, to: kept) else {
          return nil
        }
        let inserted = batch.insertedIDs.compactMap { new[$0] }.reduce(0, +)
        let removed = batch.removedIDs.compactMap { old[$0] }.reduce(0, +)
        var grown: CGFloat = 0
        if let row = batch.tapTokenRow, let height = old[row], let next = new[row] { grown = next - height }
        return inserted - removed + grown
      }
    }

    var record: SpikeTapTokenRecord?
    var holdsReads = false
    var heldReads: [@MainActor () -> Void] = []
    var before: Before?
  }

  extension HomeReplayHarness {
    static let exceptionRequirement =
      "the scan row's upper-half tap kept its lower neighbour by the upper-half exception"
    static let tokenEndedRequirement = "an inset change ended the scan row's tap token before its fill"
    /// Frames the source ticks after the tap and after an inset change before a held scan read answers.
    static let scriptedTicks = 3

    /// The source's tap tokens go into the scan step's record while one runs.
    func recordTapTokens(of source: HomeTimelineSource) {
      source.tapTokenEndHeard = { [weak self] token, reason, time in
        self?.tokens.record?.ends.append(SpikeTapTokenEnd(token: token, reason: reason.rawValue, tickTime: time))
      }
      source.tapTokenFillHeard = { [weak self] token, kept, usual, time in
        guard let self, self.tokens.record != nil else { return }
        var fill = SpikeTapTokenFill(
          token: token, tickTime: time, kept: kept?.rawValue, exception: usual == nil, usual: usual?.rawValue)
        fill.layout = kept.flatMap { self.tokenLayout(kept: $0) }
        self.tokens.record?.fills.append(fill)
      }
    }

    /// A scan read the source asked for: answered now, or kept for the step's scripted ticks.
    func answerScanRead(_ answer: @escaping @MainActor () -> Void) {
      if tokens.holdsReads {
        tokens.heldReads.append(answer)
      } else {
        answer()
      }
    }

    /// Before the list applies a batch that carries a tap token (the harness hears each batch before the list):
    /// the R6 anchor the window shows, every row's top minus the ruler in the list's layout, and the rows' heights.
    func noteTokenBatch(_ batch: TimelineApplyBatch) {
      guard batch.tapToken != nil, let list = source?.rowPlacement as? CollectionTimelineController else { return }
      var offsets: [TimelineRowID: CGFloat] = [:]
      for id in batch.rowIDs {
        if let offset = list.rulerOffset(of: id) { offsets[id] = offset }
      }
      tokens.before = HomeReplayTokenState.Before(
        batch: batch, anchor: topAnchorShown(), offsets: offsets, rows: Self.rows(of: list))
    }

    private static func rows(of list: CollectionTimelineController) -> HomeReplayTokenState.Rows {
      HomeReplayTokenState.Rows(ids: list.ids, heights: list.layout.heights)
    }

    /// The area between `list`'s insets in the window's points, read from the list now: the ruler is its top. From the
    /// list's frame, not its bounds, whose origin is the offset and would add float noise to a value that must not change.
    static func listArea(_ list: UIScrollView) -> TimelineViewport? {
      guard let parent = list.superview else { return nil }
      let frame = parent.convert(list.frame, to: nil)
      let insets = list.adjustedContentInset
      let top = frame.minY + insets.top
      return TimelineViewport(rulerY: top, minY: top, maxY: frame.maxY - insets.bottom)
    }

    /// After the list applied and measured a token's fill: where the anchor before and the kept row stand now.
    private func tokenLayout(kept: TimelineRowID) -> SpikeTapTokenLayout? {
      defer { tokens.before = nil }
      guard let before = tokens.before, let anchor = before.anchor,
        let list = source?.rowPlacement as? CollectionTimelineController,
        let anchorBefore = before.offsets[anchor], let keptBefore = before.offsets[kept],
        let anchorAfter = list.rulerOffset(of: anchor), let keptAfter = list.rulerOffset(of: kept),
        let fillHeight = before.added(from: anchor, to: kept, after: Self.rows(of: list))
      else { return nil }
      return SpikeTapTokenLayout(
        anchor: anchor.rawValue, anchorBefore: Double(anchorBefore), anchorAfter: Double(anchorAfter),
        keptBefore: Double(keptBefore), keptAfter: Double(keptAfter), fillHeight: Double(fillHeight))
    }

    /// The R6 anchor (`AnchorPicker.topAnchor`) of the rows the window shows now.
    func topAnchorShown() -> TimelineRowID? {
      guard let window = probe.window, let viewport else { return nil }
      let rows = ProbeGeometry.rowObservations(in: window, viewport: viewport, order: { _ in nil })
      return AnchorPicker.topAnchor(
        rows: rows.map { RowFrame(rowID: $0.rowID, minY: $0.minY, height: $0.height) },
        rulerY: Double(viewport.rulerY), bottomY: Double(viewport.maxY))?.frame.rowID
    }

    /// Before the exception step places the scan row: the reader taps the unread badge, through the list as the overlay
    /// does, so every post is read. The relaunch left unread posts on both sides of the row, where the list keeps the
    /// usual rule. Unmeasured. Returns why it did not work, once the jump placed the newest post and is over.
    func readEveryPost(of source: HomeTimelineSource, in window: UIWindow, viewport: TimelineViewport) async -> String?
    {
      guard
        let list = ProbeGeometry.listScrollView(in: window, viewport: viewport)?.delegate
          as? CollectionTimelineController
      else { return "no list whose unread badge the reader taps" }
      list.unreadBadgeTapped()
      let jumped = await wait(timeout: 3) {
        guard let newest = source.rowIDs.first(where: { source.post($0) != nil }) else { return false }
        return source.pendingRestore == nil && source.readingAnchor?.rowID == newest && source.unreadCount == 0
          && Self.unreadProblem(of: source, keeping: nil) == nil
      }
      _ = await wait(frames: 3)
      await waitForQuiet()
      return jumped ? nil : "the unread badge's jump did not take effect within 3 s"
    }

    /// Why the exception could not run although nothing ended its token: an unread range is left, also one the reading
    /// position reported after the row's placement opened, or the source sees unread posts on both sides of `kept`.
    static func unreadProblem(of source: HomeTimelineSource, keeping kept: TimelineRowID?) -> String? {
      guard let saved = source.savedPosition else { return "the list reported no reading position" }
      if saved.unreadRange != nil { return "an unread range is left after the unread badge's tap" }
      if let kept, source.unreadOnBothSides(keeping: kept) { return "unread posts lie on both sides of the scan row" }
      return nil
    }

    /// The scripted ticks between an older-end tap and its read's answer: the read waits until the source asked for it
    /// and `scriptedTicks` frames passed; for `tokenEnded`, an inset change of the list then ends the token, and
    /// `scriptedTicks` more frames pass. Then the read answers.
    func runScriptedTicks(_ tap: HomeReplayScanTap, list: UIScrollView) async {
      guard tap != .plain else { return }
      _ = await wait(timeout: 5) { [weak self] in !(self?.tokens.heldReads.isEmpty ?? true) }
      _ = await wait(frames: Self.scriptedTicks)
      if tap == .tokenEnded {
        // A bottom inset one point taller and back: the list's insets changed, and no row moves.
        var inset = list.contentInset
        inset.bottom += 1
        list.contentInset = inset
        inset.bottom -= 1
        list.contentInset = inset
        _ = await wait(frames: Self.scriptedTicks)
      }
      releaseScanReads()
    }

    /// Answers every held scan read and stops holding them.
    func releaseScanReads() {
      tokens.holdsReads = false
      let reads = tokens.heldReads
      tokens.heldReads = []
      for read in reads { read() }
    }

    /// The step's token requirement: for `exception`, one fill took the exception and kept `neighbour`; for
    /// `tokenEnded`, an inset change ended a token and no fill took the exception.
    func requireTokens(_ tap: HomeReplayScanTap, neighbour: TimelineRowID?, in workload: PhaseWorkload) {
      switch tap {
      case .plain:
        return
      case .exception:
        workload.require(Self.exceptionRequirement) { [weak self] _ in
          let fills = self?.tokens.record?.fills.filter(\.exception) ?? []
          return fills.count == 1 && fills[0].kept == neighbour?.rawValue && fills[0].layout != nil
        }
      case .tokenEnded:
        workload.require(Self.tokenEndedRequirement) { [weak self] _ in
          guard let record = self?.tokens.record else { return false }
          return record.ends.contains { $0.reason == TapTokenEnd.foreignOffset.rawValue }
            && !record.fills.contains(where: \.exception)
        }
      }
    }
  }
#endif
