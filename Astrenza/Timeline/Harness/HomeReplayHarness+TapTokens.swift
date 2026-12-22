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
  /// added between them.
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
    var record: SpikeTapTokenRecord?
    var holdsReads = false
    var heldReads: [@MainActor () -> Void] = []
    var layoutBefore: (anchor: TimelineRowID?, offsets: [TimelineRowID: CGFloat])?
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
    /// the R6 anchor the window shows and every row's top minus the ruler in the list's layout.
    func noteTokenBatch(_ batch: TimelineApplyBatch) {
      guard batch.tapToken != nil, let placement = source?.rowPlacement else { return }
      var offsets: [TimelineRowID: CGFloat] = [:]
      for id in batch.rowIDs {
        if let offset = placement.rulerOffset(of: id) { offsets[id] = offset }
      }
      tokens.layoutBefore = (topAnchorShown(), offsets)
    }

    /// After the list applied and measured a token's fill: where the anchor before and the kept row stand now.
    private func tokenLayout(kept: TimelineRowID) -> SpikeTapTokenLayout? {
      defer { tokens.layoutBefore = nil }
      guard let before = tokens.layoutBefore, let anchor = before.anchor, let placement = source?.rowPlacement,
        let anchorBefore = before.offsets[anchor], let keptBefore = before.offsets[kept],
        let anchorAfter = placement.rulerOffset(of: anchor), let keptAfter = placement.rulerOffset(of: kept)
      else { return nil }
      let fillHeight = (keptAfter - anchorAfter) - (keptBefore - anchorBefore)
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
