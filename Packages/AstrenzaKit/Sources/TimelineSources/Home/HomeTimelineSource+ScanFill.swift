import HomeTimeline
import TimelineRows

// MARK: The scan fill (`scanLoaded`) in its tick
extension HomeTimelineSource {
  /// The scan fills that returned since the last tick, as one fill of this tick: their posts, the scan row, for a
  /// newer-end page the gap rows at the top stretch's lower edge, the gap rows an older-end page moves, and the gaps
  /// whose rows the pages make show.
  ///
  /// The live tap token's fill does not join this tick's: it waits for a tick of its own (`applyTokenFill`).
  func takeScanFills(_ updates: [HomeUpdate], fill shared: inout HomeHeldWork) {
    guard let first = span.fills.first else { return }
    guard holdsScanFillForItsTick(first), let token = first.token else {
      return takeScanFills(updates, into: &shared)
    }
    var own = HomeHeldWork(ids: [])
    takeScanFills(updates, into: &own)
    tapTokens.fill = .scan(token: token, work: own)
  }

  private func takeScanFills(_ updates: [HomeUpdate], into fill: inout HomeHeldWork) {
    for update in updates { fill.ids += update.loaded }
    for scan in span.fills {
      fill.scanEnd = scan.end
      for gap in [Self.scanRowID] + scan.edgeGaps + scan.moved where !fill.gaps.contains(gap) { fill.gaps.append(gap) }
      fill.movedGaps += scan.moved
      fill.exposedGaps += scan.exposed
      if let token = scan.token { fill.tokens.append(token) }
    }
    span.fills = []
  }

  /// The tick's top inserts and fills, in order: the scan fill's rows settle first (`settleScanFill`), then the top
  /// posts, the fills' posts, the gap rows the scan fill moves and those its page makes show. The
  /// `scanKeyPinnedAtTopEdge` mutant settles after the top posts.
  func insertTopAndFill(_ work: inout HomeTickWork, _ builder: inout HomeBatchBuilder) {
    // The posts of the scan read land now: the row, the badge and the reader's place follow the span left after them, and
    // the gaps reported among them meanwhile land too.
    if work.filledGaps.contains(Self.scanRowID) {
      span.waiting = nil
      work.exposedGaps = span.exposedGaps.union(work.exposedGaps).sorted()
    }
    if mutant != .scanKeyPinnedAtTopEdge { settleScanFill(&work, &builder) }
    insertTop(work.top, &builder)
    if mutant == .scanKeyPinnedAtTopEdge { settleScanFill(&work, &builder) }
    insertFill(work.fill, gap: work.filledGap, &builder)
    moveGapRows(&work, &builder)
    insertExposedGaps(&work, &builder)
  }

  /// Before anything of the tick that applies a scan fill lands (its top inserts, its posts, the late changes released
  /// with it), the rows the fill moves leave (they come back after the posts, `moveGapRows`), and no row is pinned
  /// after. Every row left is in order, so each insert is placed where its order puts it; the scan row leaves after the
  /// posts when the stretches merged (`applyScanRow`).
  func settleScanFill(_ work: inout HomeTickWork, _ builder: inout HomeBatchBuilder) {
    guard work.scanFill != nil else { return }
    for id in work.movedGaps {
      guard case .homeGap(let gap) = modelsByID[id]?.content else { continue }
      removeRow(id, &builder)
      work.movingGaps.append((id, gap))
    }
    span.pinned = [:]
  }

  /// The gap rows the scan fill moves, after its posts landed: each comes back where it sorts now under its next id,
  /// named as filled with the scan row. A row queued to leave in this batch because another gap takes its place
  /// (`queueGone`, `queueReplacedGapRows`) left with the others and does not come back: under its next id nothing would
  /// remove it here, and it would show beside its replacement until the next tick. The `replacedGapRowComesBack` mutant
  /// brings it back.
  func moveGapRows(_ work: inout HomeTickWork, _ builder: inout HomeBatchBuilder) {
    guard !work.movingGaps.isEmpty else { return }
    let gaps = visibleGaps().values
    for (id, gap) in work.movingGaps {
      let replaced = work.gapRemovals.contains(id) && gaps.contains { $0.range.overlaps(gap.range) }
      if replaced, mutant != .replacedGapRowComesBack {
        work.movedGapIDs.append(id)
        continue
      }
      guard let lower = HomeGap.lowerBound(of: id), let key = gapKey(gap) else { continue }
      gapGenerations[lower, default: 0] += 1
      insertGapRow(gap, at: landingIndex(key, from: 0), &builder)
      let next = gapRowID(lowerBound: lower)
      work.filled(next)
      work.movedGapIDs += [id, next]
    }
  }

  /// The gap rows the scan fill's page makes show, after its posts landed: each where it sorts, named as filled from
  /// the fill's end. A gap the sync no longer reports, or one shown meanwhile, gets none here.
  func insertExposedGaps(_ work: inout HomeTickWork, _ builder: inout HomeBatchBuilder) {
    guard !work.exposedGaps.isEmpty else { return }
    let gaps = visibleGaps()
    for lower in work.exposedGaps {
      span.exposedGaps.remove(lower)
      let id = gapRowID(lowerBound: lower)
      guard indexByID[id] == nil, let gap = gaps[lower], let key = gapKey(gap) else { continue }
      insertGapRow(gap, at: landingIndex(key, from: 0), &builder)
      work.filled(id)
      work.exposedGapIDs.append(id)
    }
  }
}
