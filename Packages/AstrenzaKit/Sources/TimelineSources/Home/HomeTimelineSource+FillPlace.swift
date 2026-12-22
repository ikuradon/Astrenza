import HomeTimeline
import TimelineRows

/// The reader's place after a load row's fill whose posts landed above the row the list kept (decision 0002, "Unread
/// badge" and "Gap load, Anchoring"): which side of the unread range they are on, and whether the upper-half exception
/// may put them there.
extension HomeTimelineSource {
  /// The one place that decides whether unread posts would lie both above and below the reader: the place the list keeps
  /// lies strictly inside the unread range. The list asks it before it takes the upper-half exception, and the report
  /// after the fill follows the same answer (`fillEntry(_:)`). Read from the range as it is when the fill applies.
  public func unreadOnBothSides(keeping kept: TimelineRowID) -> Bool {
    if mutant == .exceptionWithUnreadOnBothSides { return false }
    guard let range = unread.range else { return false }
    if mutant == .noExceptionWithARange { return true }
    return range.contains(placeOfKept(kept))
  }

  /// The reading position after a fill, with the row the list kept: the side holds while this report is read, so a report
  /// of a row that is no post, or one that changes nothing, leaves none behind.
  public func reportReadingAnchor(_ anchor: TimelineAnchor, afterFillKeeping kept: TimelineRowID?) {
    tapTokens.kept = kept
    readingAnchor = anchor
    tapTokens.kept = nil
  }

  /// Which side of the unread range a fill that kept `kept` puts the reader on; `nil` when neither end is theirs to move
  /// from below: no range, or a kept place at or above its upper end.
  func fillEntry(_ kept: TimelineRowID) -> HomeFillEntry? {
    guard let range = unread.range else { return nil }
    if unreadOnBothSides(keeping: kept) { return .inside }
    return placeOfKept(kept) < range.lower ? nil : .below
  }

  /// Where the kept row stands among the posts: its post's order (also of a post whose deletion waits), or for a row that
  /// is no post the nearest post's below it. The scan row on the way stands for the posts it hides right below the top
  /// stretch, also those a read loaded that have not landed yet, so it is that stretch's edge as the list shows it
  /// (`readerSpanEdge`), not the next post shown. With no post below, the oldest post shown while
  /// older ones stay in the store (the range may reach into them), else the end of the timeline.
  private func placeOfKept(_ kept: TimelineRowID) -> HomeOrder {
    if let index = index(of: kept) {
      for row in rows[index...] {
        if let order = order(row.id) { return order }
        if row.id == Self.scanRowID, let edge = readerSpanEdge { return edge }
      }
    }
    let oldest = materializer.closed ? rows.last { order($0.id) != nil }.flatMap { order($0.id) } : nil
    return oldest ?? HomeGapKeys.key(.min)
  }
}
