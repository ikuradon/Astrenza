import HomeTimeline

/// Where the list jumps after the reader was away (docs/spec.md, H3): the row of a gap that goes on past the moment the
/// app stopped reading stands above what came before, not at the gap's oldest second among it.
struct HomeGapJumps {
  /// The moments, oldest first (`SyncState.jumps`).
  var reported: [Int64] = []
  /// The newest post read when the list opened: what the run of the app before this one tells of it.
  var opened: Int64?
  /// The second such a gap's row sorts at, by lower bound. A row that shows keeps it, whatever is reported later.
  var seconds: [Int64: Int64] = [:]

  /// Above everything up to the moment, and above the newest post read when that is later: whoever reads on upwards
  /// comes to the row, and somebody's clock may be ahead.
  func second(of gap: ClosedRange<Int64>, read: Int64?) -> Int64? {
    guard let jump = reported.first(where: gap.contains) ?? opened.flatMap({ gap.contains($0) ? $0 : nil }) else {
      return nil
    }
    let last = read.map { gap.contains($0) ? max($0, jump) : jump } ?? jump
    return last == .max ? last : last + 1
  }
}

extension HomeTimelineSource {
  /// The second at which the row of a gap from `lower` on sorts.
  func gapSecond(_ lower: Int64) -> Int64 { gapJumps.seconds[lower] ?? lower }

  /// Places the reported gaps that have no row yet; one that waits for its place to leave the screen waits anew.
  func placeGapsAtJumps(now: Double) {
    guard !reportedGaps.isEmpty || !gapJumps.seconds.isEmpty else { return }
    let shown = Set(rows.lazy.compactMap { HomeGap.lowerBound(of: $0.id) })
    let old = gapJumps.seconds
    var seconds = old.filter { shown.contains($0.key) }
    for gap in reportedGaps
    where !shown.contains(gap.lowerBound) && gap.lowerBound != parting.start && isInTopStretch(gap) {
      seconds[gap.lowerBound] = gapJumps.second(of: gap, read: unread.marker?.createdAt)
    }
    guard seconds != old else { return }
    gapJumps.seconds = seconds
    changes.reviseWaiting(ending: .dropped, time: now) { change in
      if case .insertGap(let lower, _) = change, seconds[lower] != old[lower] { return nil }
      return change
    }
  }

  /// No post stands above the place of the gap from `lower` on: the network went a moment ago, or nobody answered yet. A
  /// row there would come and go at the top of the list with every break.
  func isNoJumpYet(_ lower: Int64) -> Bool {
    guard let second = gapJumps.seconds[lower], indexByID[gapRowID(lowerBound: lower)] == nil else { return false }
    return materializer.order.first.map { HomeGapKeys.key(second) < $0 } ?? true
  }

  /// The gap lies above everything the list left out: a row further up would stand in another stretch than its gap.
  private func isInTopStretch(_ gap: ClosedRange<Int64>) -> Bool {
    let shape = materializer.shape
    guard shape.lower != nil else { return true }
    return shape.top.lower.map { $0.createdAt <= gap.lowerBound } ?? false
  }
}
