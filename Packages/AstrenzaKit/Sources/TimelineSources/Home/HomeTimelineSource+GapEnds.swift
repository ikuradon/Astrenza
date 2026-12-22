import HomeTimeline
import NostrKit
import SyncCore
import TimelineRows

/// An older-end load of a gap row (decision 0002, "Gap load"): a slice from the oldest end of the part of the gap the
/// row shows, as long as the row's span, whose posts are parked as they arrive and apply in one batch when the load
/// ended. Why not as they arrive, as a newer end's do: an older end's posts land next to the post below the row, so the
/// list would move again and again while relays answer; parked, it moves at most once per tap.
struct HomeOlderGapLoad: Hashable, Sendable {
  /// The slice asked for: the posts stored inside it while the load runs are its.
  let slice: ClosedRange<Int64>
  /// The posts it brought so far, in arrival order.
  var parked: [EventID] = []
  /// The tap token of the tap that started it (`nil`: none, or the list it was started on was replaced).
  var token: Int?

  /// A row's first span: an hour.
  static let firstSpan = GapFillRequest.spans.lowerBound
  /// A slice that brought fewer posts than this, and left no hole, doubles the row's span.
  static let fewPosts = 50

  /// The row's span after a slice of `span`: halved after a slice a relay's page budget or time cut short (the hole
  /// left next to the reader gets a narrower slice next), doubled after one that brought fewer than `fewPosts` posts
  /// and left no hole, else kept; always within the spans a slice may have (`GapFillRequest.spans`: an hour to a day).
  static func nextSpan(after span: Int64, brought: Int, cut: Bool, failed: Bool) -> Int64 {
    let spans = GapFillRequest.spans
    let next = cut ? span / 2 : !failed && brought < fewPosts ? span * 2 : span
    return min(max(next, spans.lowerBound), spans.upperBound)
  }
}

/// The older ends of a source's gap rows: the loads running, by the gap's lower bound; each row's span for its next
/// slice, kept for the session and carried to the row that takes its place; the ended loads a relay's page budget or
/// time cut short.
struct HomeGapEnds {
  var loads: [Int64: HomeOlderGapLoad] = [:]
  var spans: [Int64: Int64] = [:]
  var cut: Set<Int64> = []

  /// The span of gap `lower`'s next slice.
  func span(_ lower: Int64) -> Int64 {
    spans[lower] ?? HomeOlderGapLoad.firstSpan
  }

  /// An older-end load of gap `lower` starts over `range` (the part the row shows), carrying the tap's `token`: the
  /// sync's end, a slice of the row's span, as the sync clamps it.
  mutating func begin(_ lower: Int64, over range: ClosedRange<Int64>, token: Int? = nil) -> GapEnd {
    let request = GapFillRequest(range, end: .older(span: span(lower)))
    loads[lower] = HomeOlderGapLoad(slice: request.asked(unixNow: .max) ?? range, token: token)
    return request.end
  }

  /// What a rebuilt list takes over: the loads without their parked posts (the rebuilt list reads what was stored from
  /// the store, and parks what arrives after) and without their tap tokens (the list that held them was replaced), the
  /// spans and the cuts. The `tokenSurvivesRebuild` mutant keeps the tokens (`keepingTokens`).
  func takenOver(keepingTokens: Bool = false) -> HomeGapEnds {
    HomeGapEnds(
      loads: loads.mapValues { HomeOlderGapLoad(slice: $0.slice, token: keepingTokens ? $0.token : nil) }, spans: spans,
      cut: cut)
  }
}

extension HomeTimelineSource {
  /// Whether gap `lower`'s ended load waits to end: an older end during a momentum (its row stays loading and its
  /// posts parked, so that they apply with the row's new state in one batch once the momentum ended), unless the
  /// `olderFillInPieces` mutant applied them as they came.
  func olderEndWaits(_ lower: Int64) -> Bool {
    gapEnds.loads[lower] != nil && mutant != .olderFillInPieces && (growthHold?.holdsStructure() ?? false)
  }

  /// Gap `lower`'s load ended: for an older end, its parked posts join `fresh`, with its row as the row they fill from
  /// the older end, also when it brought none (its row's removal or change is that fill's), and the row's span changes
  /// by what the slice brought. Returns that span (`nil` for a newer end), which a gap that takes the row's place
  /// carries.
  func endOlderLoad(_ lower: Int64, failed: Bool, into fresh: inout HomeHeldWork) -> Int64? {
    let cut = gapEnds.cut.remove(lower) != nil
    guard let older = gapEnds.loads.removeValue(forKey: lower) else { return nil }
    let id = gapRowID(lowerBound: lower)
    fresh.ids += older.parked
    if !fresh.gaps.contains(id) { fresh.gaps.append(id) }
    fresh.olderGaps.append(id)
    if let token = older.token { fresh.tokens.append(token) }
    let span = HomeOlderGapLoad.nextSpan(
      after: gapEnds.span(lower), brought: older.parked.count, cut: cut, failed: failed)
    gapEnds.spans[lower] = span
    return span
  }

  /// Post `id`, which a gap load brought: a newer end's fills its row in this tick; an older end's is parked until the
  /// load ends (`finishGapLoads`), unless the `olderFillInPieces` mutant applies it now.
  func takeGapPost(_ id: EventID, of lower: Int64, fill: inout HomeHeldWork) {
    let gap = gapRowID(lowerBound: lower)
    if gapEnds.loads[lower] != nil {
      guard mutant == .olderFillInPieces else {
        gapEnds.loads[lower]?.parked.append(id)
        return
      }
      if !fill.olderGaps.contains(gap) { fill.olderGaps.append(gap) }
    }
    fill.ids.append(id)
    if !fill.gaps.contains(gap) { fill.gaps.append(gap) }
  }
}
