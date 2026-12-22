import HomeTimeline
import TimelineRows

/// The span as the list shows it: the stored posts the scan row stands for, those the read marker leaves unread, and the
/// edges of the stretches around the row.
struct HomeShownSpan {
  let total: Int
  let unread: Int
  /// The top stretch's lower edge and the lower stretch's upper one.
  let above: HomeOrder
  let below: HomeOrder
}

// MARK: Between a load's answer and the batch that lands its posts
extension HomeTimelineSource {
  /// The one place that says which span the list shows: from a scan read's answer until the batch that lands its posts
  /// the span before the read, else the materializer's; `nil` without one. (The answer moves the materializer's cursors
  /// at once, and merges the stretches when nothing is left between them.) What the reader sees or has read is judged by
  /// it (the row, the badge, the edge a crossing or a kept row is judged at). What is loaded next, counted, or placed
  /// among the rows follows the materializer's cursors (`HomeWindowShape`).
  var shownSpan: HomeShownSpan? { span.waiting ?? loadedSpan }

  private var loadedSpan: HomeShownSpan? {
    guard let total = materializer.shape.span?.total, let above = materializer.shape.top.lower,
      let below = materializer.shape.lower?.upper
    else { return nil }
    return HomeShownSpan(total: total, unread: span.unread, above: above, below: below)
  }

  /// The top stretch's lower edge the reader's place is judged at, while the scan row hides posts below it. The
  /// `readerJudgedByLoadedEdge` mutant takes the edge the read left.
  var readerSpanEdge: HomeOrder? {
    (mutant == .readerJudgedByLoadedEdge ? loadedSpan : shownSpan)?.above
  }

  /// A scan read returned, before its page applies to the materializer: until its posts land the list shows the span as it
  /// is now, and the row takes no second tap. The `waitingScanShowsItsCounts` mutant keeps nothing.
  func noteWaitingScan() {
    guard mutant != .waitingScanShowsItsCounts else { return }
    span.waiting = loadedSpan
  }

  /// The gaps not shown yet whose rows belong to a fill that has not landed yet: they land with it, as those reported
  /// with the load's end do, and are no late inserts meanwhile (one that waits already stops). Returns those that land
  /// after this tick's batch: with `scanLands`, not the scan fill's. The `waitingFillsGapsLate` mutant reserves none.
  @discardableResult
  func reserveGapsForWaitingFills(scanLands: Bool = false, now: Double) -> Set<Int64> {
    guard mutant != .waitingFillsGapsLate else { return [] }
    let hidden = visibleGaps().values.filter { indexByID[gapRowID(lowerBound: $0.range.lowerBound)] == nil }
    let ofScan = reserveGapsForScanFill(hidden)
    let ofGap = gapsOfWaitingGapFill(hidden)
    let reserved = ofScan.union(ofGap)
    guard !reserved.isEmpty else { return [] }
    changes.reviseWaiting(ending: .dropped, time: now) { change in
      if case .insertGap(let lower, _) = change, reserved.contains(lower) { return nil }
      return change
    }
    return scanLands ? ofGap : reserved
  }

  /// Those among the posts of a scan read that have not landed, also while a momentum holds them.
  private func reserveGapsForScanFill(_ hidden: [HomeGap]) -> Set<Int64> {
    guard let waiting = span.waiting, mutant != .scanExposedGapsLate else { return [] }
    let among = hidden.filter { gap in
      gapKey(gap).map { waiting.above < $0.order && $0.order < waiting.below } ?? false
    }
    let reserved = Set(among.map(\.range.lowerBound))
    span.exposedGaps.formUnion(reserved)
    return reserved
  }

  /// Those that overlap the range loaded by the gap load that waits for a tick of its own: they take the tapped row's
  /// place when it ends (`finishGapLoad`). (A momentum leaves an ended load unfinished, its row loading.)
  private func gapsOfWaitingGapFill(_ hidden: [HomeGap]) -> Set<Int64> {
    guard case .gap(_, let lower) = tapTokens.fill, let loaded = loadingGaps[lower] else { return [] }
    return Set(hidden.filter { $0.range.overlaps(loaded) }.map(\.range.lowerBound)).subtracting(loadingGaps.keys)
  }

  /// Whether the gap of shown row `id` is gone and one of `lowers`, whose rows land later, takes its place.
  func isReplaced(_ id: TimelineRowID, by lowers: Set<Int64>, _ gaps: [Int64: HomeGap]) -> Bool {
    guard case .homeGap(let shown) = modelsByID[id]?.content, gaps[shown.range.lowerBound] == nil else { return false }
    return lowers.contains { gaps[$0]?.range.overlaps(shown.range) == true }
  }

  /// The shown gap rows, besides the tapped one, that a gap landing with `fill` takes the place of (`isReplaced`): they
  /// leave in its batch, as rows it fills. Left to the next tick, they would show beside the row that replaced them, and
  /// then take their height away without a row coming for it.
  func queueReplacedGapRows(by fill: HomeTokenFill, _ work: inout HomeTickWork) {
    let gaps = visibleGaps()
    var landing = Set(work.carriedInserts)
    if case .scan = fill { landing.formUnion(span.exposedGaps.union(work.exposedGaps)) }
    guard !landing.isEmpty else { return }
    for row in rows where isReplaced(row.id, by: landing, gaps) && !work.gapRemovals.contains(row.id) {
      work.gapRemovals.append(row.id)
      work.filled(row.id)
    }
  }
}
