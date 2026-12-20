import HomeTimeline
import TimelineRows

// MARK: The scan fill (`scanLoaded`) in its tick
extension HomeTimelineSource {
  /// The scan fills that returned since the last tick, as one fill of this tick: their posts, the scan row, for a
  /// newer-end page the gap rows at the top stretch's lower edge, the gap rows an older-end page moves, and the gaps
  /// whose rows the pages make show.
  func takeScanFills(_ updates: [HomeUpdate], fill: inout HomeHeldWork) {
    guard !span.fills.isEmpty else { return }
    for update in updates { fill.ids += update.loaded }
    for scan in span.fills {
      fill.scanEnd = scan.end
      for gap in [Self.scanRowID] + scan.edgeGaps + scan.moved where !fill.gaps.contains(gap) { fill.gaps.append(gap) }
      fill.movedGaps += scan.moved
      fill.exposedGaps += scan.exposed
    }
    span.fills = []
  }

  /// Before a scan fill's posts are placed, the rows its reads pinned (`scanLoaded`) sort where they belong again, and
  /// those that no longer stand there leave: the gap rows the fill moves (they come back after the posts,
  /// `moveGapRows`) and, when the stretches merged, the scan row (it leaves in this batch, named as filled). Every row
  /// left is then in order, so each post is placed where its order puts it. The `scanFillUnsettled` mutant places the
  /// posts while the rows are still pinned.
  func settleScanFill(_ work: inout HomeTickWork, _ builder: inout HomeBatchBuilder) {
    guard work.scanFill != nil else { return }
    for id in work.movedGaps {
      guard case .homeGap(let gap) = modelsByID[id]?.content else { continue }
      removeRow(id, &builder)
      work.movingGaps.append((id, gap))
    }
    guard mutant != .scanFillUnsettled else { return }
    span.pinned = [:]
    if materializer.shape.span == nil { removeRow(Self.scanRowID, &builder) }
  }

  /// The gap rows the scan fill moves, after its posts landed: each comes back where it sorts now under its next id,
  /// named as filled with the scan row.
  func moveGapRows(_ work: inout HomeTickWork, _ builder: inout HomeBatchBuilder) {
    for (id, gap) in work.movingGaps {
      guard let lower = HomeGap.lowerBound(of: id), let key = gapKey(gap) else { continue }
      gapGenerations[lower, default: 0] += 1
      insertGapRow(gap, at: landingIndex(key, from: 0), &builder)
      let next = gapRowID(lowerBound: lower)
      work.filled(next)
      work.movedGapIDs += [id, next]
    }
    if mutant == .scanFillUnsettled, work.scanFill != nil { span.pinned = [:] }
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
