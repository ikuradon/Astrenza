import HomeTimeline
import TimelineRows

/// A gap row on screen whose gap's oldest end moved without a load of the row (a backfill, a slice of older posts a
/// silent relay missed): it stays where it is and tappable, waits like a late removal (R11), and the gaps left in its
/// range take its place once it is off screen.
extension HomeTimelineSource {
  /// The gap of a row still shown though the sync reports what is left of it under another oldest end (`rowsKept`).
  func movedGap(_ id: TimelineRowID) -> HomeGap? {
    guard case .homeGap(let row) = modelsByID[id]?.content, reportedGaps.contains(where: { $0.overlaps(row.range) })
    else { return nil }
    return row
  }

  /// The shown rows that stay though what is left of their gap is reported under another oldest end, by lower bound:
  /// those on screen. Nobody asked for the exchange, and the posts below the row would jump by its height. A load of the
  /// row that just ended is the user's own, and so is a scan row's fill that lands now.
  func rowsKept(_ gaps: [Int64: HomeGap], shown: Set<Int64>, scanLands: Bool) -> Set<Int64> {
    guard !scanLands, let hold = growthHold else { return [] }
    let left = gaps.values.map(\.range) + gapsAtEnd()
    return shown.filter { lower in
      let id = gapRowID(lowerBound: lower)
      guard gaps[lower] == nil, !endedGapLoads.contains(lower), case .homeGap(let row) = modelsByID[id]?.content
      else { return false }
      return left.contains { $0.overlaps(row.range) } && hold.isOnScreen(.row(id))
    }
  }

  /// A row that stays (`rowsKept`) waits like a late removal. Posts are still missing in its range, so it stays a button
  /// (`movedGap`).
  func keepMovedRow(_ id: TimelineRowID, waiting: Bool, _ work: inout HomeTickWork, now: Double) {
    guard case .homeGap(let row) = modelsByID[id]?.content else { return }
    let load = failedGaps[row.range.lowerBound].map { HomeGap.Load.failed($0) } ?? .idle
    if row.load != load { work.gapUpdates.append(HomeGap(range: row.range, load: load)) }
    if !waiting { changes.waitLate(.removeGap(id), request: nil, time: now) }
  }
}
