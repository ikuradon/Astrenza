import HomeTimeline
import TimelineRows

/// The span as the scan row and the badge keep showing it while an older-end read's posts wait for a tick of their own
/// (the upper-half exception), also when a momentum holds them then: its counts and edges before the read, loading. The
/// read's own counts show in the batch that lands its posts, so each post counts once, in the span or as a row.
struct HomeWaitingScan {
  /// The tap token of the read.
  let token: Int
  let total: Int
  let unread: Int
  /// The top stretch's lower read cursor and the lower stretch's upper one.
  let above: HomeOrder
  let below: HomeOrder
}

// MARK: While the live tap token's fill waits for a tick of its own
extension HomeTimelineSource {
  /// An older-end read of the live tap token returned: its fill waits for a tick of its own, and until its posts land the
  /// row and the badge keep the span as it was. Any other read's counts show from its answer on, as its fill joins the
  /// next tick's batch. The `waitingScanShowsItsCounts` mutant keeps nothing.
  func noteWaitingScan(_ read: HomeScanRead) {
    guard mutant != .waitingScanShowsItsCounts, read.request.end == .older, isLiveToken(span.readToken),
      let token = span.readToken, let total = materializer.shape.span?.total,
      let above = materializer.shape.top.lower, let below = materializer.shape.lower?.upper
    else { return }
    span.waiting = HomeWaitingScan(token: token, total: total, unread: span.unread, above: above, below: below)
  }

  /// The gaps not shown yet whose rows belong to the fill that waits for a tick of its own: they land with it, as those
  /// reported with the load's end do, and are no late inserts meanwhile (one that waits already stops). For a gap load,
  /// the gaps that overlap the range it loads, which take the tapped row's place when it ends (`finishGapLoad`); for a
  /// scan read, those whose rows sort among the posts it brings. The `waitingFillsGapsLate` mutant reserves none.
  @discardableResult
  func reserveGapsForTokenFill(now: Double) -> Set<Int64> {
    guard mutant != .waitingFillsGapsLate, let fill = tapTokens.fill else { return [] }
    let hidden = visibleGaps().values.filter { indexByID[gapRowID(lowerBound: $0.range.lowerBound)] == nil }
    var reserved: Set<Int64>
    switch fill {
    case .gap(_, let lower):
      guard let loaded = loadingGaps[lower] else { return [] }
      reserved = Set(hidden.filter { $0.range.overlaps(loaded) }.map(\.range.lowerBound)).subtracting(loadingGaps.keys)
    case .scan(let token, var work):
      guard let waiting = span.waiting else { return [] }
      let among = hidden.filter { gap in
        gapKey(gap).map { waiting.above < $0.order && $0.order < waiting.below } ?? false
      }
      reserved = Set(among.map(\.range.lowerBound))
      work.exposedGaps += reserved.subtracting(work.exposedGaps).sorted()
      span.exposedGaps.formUnion(reserved)
      tapTokens.fill = .scan(token: token, work: work)
    }
    guard !reserved.isEmpty else { return [] }
    changes.reviseWaiting(ending: .dropped, time: now) { change in
      if case .insertGap(let lower, _) = change, reserved.contains(lower) { return nil }
      return change
    }
    return reserved
  }
}
