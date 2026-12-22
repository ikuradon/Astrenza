import HomeTimeline
import TimelineRows

/// The fill of a live tap token, ready and waiting for a tick of its own: a scan read's fill, or a gap row's older-end
/// load that ended.
enum HomeTokenFill {
  case scan(token: Int, work: HomeHeldWork)
  case gap(token: Int, lower: Int64)

  var token: Int {
    switch self {
    case .scan(let token, _), .gap(let token, _): token
    }
  }
}

/// What the source knows of the list's tap token (decision 0002, "Gap load, Anchoring": the upper-half exception): the
/// live one (the list's last upper-half tap on a load row, until the list ended it), the one the next load the tap starts
/// carries, the token's fill waiting for its own tick, and a mutant's label for the tick's batch.
struct HomeTapTokens {
  var live: Int?
  var pending: Int?
  var fill: HomeTokenFill?
  var label: (token: Int, row: TimelineRowID)?
  /// The row the list kept in place below a fill's posts, while it reports the reading position after that fill
  /// (`reportReadingAnchor(_:afterFillKeeping:)`), with or without a token.
  var kept: TimelineRowID?
  /// This tick gave a waiting fill back to the usual path: no fill waits for a tick of its own again in it, so nothing
  /// that keeps arriving can starve it.
  var waived = false
}

// MARK: The tap token
extension HomeTimelineSource {
  /// A load row's tap, with the frames the list decided its end on and its tap token: told to the replay's trace. A token
  /// is live from here, and the load the tap starts carries it (`loadGap(_:end:)`), for an older end this list accepts.
  public func loadRowTapped(_ tap: TimelineLoadTap) {
    if let token = tap.token, tap.end == .older, acceptsOlderEnd(for: tap.rowID) {
      tapTokens.live = token
      tapTokens.pending = token
    }
    loadRowTapHeard?(tap, currentTime)
  }

  /// The list ended tap token `token`: its fill, when it comes, applies with the rest of its tick under the usual rule.
  public func tapTokenEnded(_ token: Int, reason: TapTokenEnd) {
    if tapTokens.live == token { tapTokens.live = nil }
    if tapTokens.pending == token { tapTokens.pending = nil }
    tapTokenEndHeard?(token, reason, currentTime)
  }

  /// The list applied the fill of tap token `token`: told to the replay's trace with the row it kept.
  public func tapTokenFillApplied(_ token: Int, kept: TimelineRowID?, usual: TapTokenUsual?) {
    tapTokenFillHeard?(token, kept, usual, currentTime)
  }

  /// Whether a fill of tap token `token` is the live token's, so it applies in a tick of its own.
  func isLiveToken(_ token: Int?) -> Bool {
    guard let token else { return false }
    return tapTokens.live == token
  }

  /// The live token's scan fill, which this tick takes, applies alone in the next tick (`applyTokenFill`); the
  /// `exceptionInMixedBatch` mutant applies it now with the rest of the tick and labels the batch with the token.
  /// Returns whether it waits.
  func holdsScanFillForItsTick(_ fill: HomeScanFill) -> Bool {
    guard updates == .live, !tapTokens.waived, span.fills.count == 1, fill.end == .older, isLiveToken(fill.token),
      let token = fill.token
    else { return false }
    if mutant == .exceptionInMixedBatch {
      tapTokens.label = (token, Self.scanRowID)
      return false
    }
    return true
  }

  /// The live token's older-end gap load `lower` ended: it ends alone in the next tick (`applyTokenFill`); the
  /// `exceptionInMixedBatch` mutant ends it now with the rest of the tick and labels the batch with the token. Returns
  /// whether it waits.
  func holdsGapFillForItsTick(_ lower: Int64) -> Bool {
    guard !tapTokens.waived, let load = gapEnds.loads[lower], isLiveToken(load.token), let token = load.token else {
      return false
    }
    if mutant == .exceptionInMixedBatch {
      tapTokens.label = (token, gapRowID(lowerBound: lower))
      return false
    }
    tapTokens.fill = .gap(token: token, lower: lower)
    return true
  }

  /// The tick that may apply the live token's fill alone, after the hold was polled (`work` holds what it released):
  /// returns the fill when this tick applies it and nothing else; else the fill (if any) goes back to the usual path,
  /// into `fresh`, to apply with the rest of this tick under the usual rule. What else arrived waits for the next tick.
  /// The `exceptionAfterTwoTicks` mutant applies the rest of this tick with it, labelled with the token.
  func takeTokenFill(_ work: HomeTickWork, fresh: inout HomeHeldWork) -> HomeTokenFill? {
    tapTokens.waived = false
    tapTokens.label = nil
    guard let fill = tapTokens.fill else { return nil }
    tapTokens.fill = nil
    let alone =
      isLiveToken(fill.token) && work.isEmpty && changes.held.isEmpty && !(growthHold?.holdsStructure() ?? false)
    if alone && mutant != .exceptionAfterTwoTicks { return fill }
    tapTokens.waived = true
    if alone { tapTokens.label = (fill.token, row(of: fill)) }
    if case .scan(_, let held) = fill { merge(held, into: &fresh) }
    return nil
  }

  private func row(of fill: HomeTokenFill) -> TimelineRowID {
    switch fill {
    case .scan: Self.scanRowID
    case .gap(_, let lower): gapRowID(lowerBound: lower)
    }
  }

  private func merge(_ held: HomeHeldWork, into fresh: inout HomeHeldWork) {
    fresh.ids += held.ids
    for gap in held.gaps where !fresh.gaps.contains(gap) { fresh.gaps.append(gap) }
    if let end = held.scanEnd { fresh.scanEnd = end }
    fresh.movedGaps += held.movedGaps
    fresh.exposedGaps += held.exposedGaps
    fresh.olderGaps += held.olderGaps
  }

  /// The live token's fill, alone in its tick: its posts, its row's removal or update, the gap rows its page makes show
  /// or moves, and the gap rows that take a gap row's place; nothing else this tick took or released. The batch carries
  /// the token, so the list may keep the row's lower neighbour in place (the upper-half exception).
  func applyTokenFill(_ fill: HomeTokenFill, now: Double) {
    var work = HomeTickWork()
    var fresh = HomeHeldWork(ids: [])
    let row = row(of: fill)
    switch fill {
    case .scan(_, let held):
      fresh = held
    case .gap(_, let lower):
      if let failure = finishingGapLoads[lower] { finishGapLoad(lower, failure: failure, into: &fresh) }
    }
    queueFill(fresh, &work, now: now)
    if case .gap(_, let lower) = fill { queueFilledGapRow(lower, row: row, &work, now: now) }
    var builder = HomeBatchBuilder()
    insertTopAndFill(&work, &builder)
    applyGapRows(work, &builder)
    if case .scan = fill { applyScanRow(work, &builder) }
    insertFirstGapRows(work, &builder)
    recount()
    tapTokens.label = (fill.token, row)
    let batch = applyBatch(work, builder, now: now)
    notifyObservers(batch)
    feedResolvers(changed: batch)
  }

  /// The gap rows of the live token's gap load that ended in this tick: the tapped row's removal or update, and the gaps
  /// that take its place (`carriedGaps`), as `queueGapRows` handles them; every other gap row waits for the next tick.
  private func queueFilledGapRow(_ lower: Int64, row id: TimelineRowID, _ work: inout HomeTickWork, now: Double) {
    let gaps = visibleGaps()
    let shown = Set(rows.lazy.compactMap { HomeGap.lowerBound(of: $0.id) })
    let carried = Set(carriedGaps.filter { $0.value == id && gaps[$0.key] != nil && !shown.contains($0.key) }.keys)
    if !carried.isEmpty {
      changes.reviseWaiting(ending: .dropped, time: now) { change in
        if case .insertGap(let lower, _) = change, carried.contains(lower) { return nil }
        return change
      }
      work.carriedInserts = carried.sorted()
      for key in carried { carriedGaps[key] = nil }
    }
    if shown.contains(lower) {
      if let gap = gaps[lower] {
        if case .homeGap(let current) = modelsByID[id]?.content, current != gap { work.gapUpdates.append(gap) }
      } else {
        let (_, removing) = waitingGapChanges()
        queueGone(id, gaps: gaps, waiting: removing.contains(id), &work, now: now)
      }
    }
    endedGapLoads.remove(lower)
  }
}
