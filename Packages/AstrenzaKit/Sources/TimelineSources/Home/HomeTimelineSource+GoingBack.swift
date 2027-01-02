import HomeTimeline
import TimelineRows

/// Where the reader was when one tap took the list to its top, and what was unread there: at the top everything counts as
/// read.
struct PlaceLeft {
  let anchor: TimelineAnchor
  let order: HomeOrder?
  let unread: HomeUnread
}

/// To the top and back (docs/spec.md, "Tabs"), and back from a screen that was closed.
extension HomeTimelineSource {
  /// Another list shows the rows now. It begins where the last one was: the screen was closed and opened again, or all the
  /// tabs were made anew. The first one has no place to come back to but the saved one (`restore(_:)`).
  func listCame() {
    defer { hadList = true }
    guard hadList, pendingRestore == nil, let readingAnchor, index(of: readingAnchor.rowID) != nil else { return }
    requestRestore(readingAnchor, holdsPosition: true)
  }

  /// The tab, the pill or the status bar was tapped, and the list is not at its top.
  public func leftForTop() {
    placeLeft = readingAnchor.map { PlaceLeft(anchor: $0, order: order($0.rowID), unread: unread) }
  }

  /// The reader goes on from another place.
  public func forgetPlaceLeft() {
    if placeLeft != nil { placeLeft = nil }
  }

  /// Back to the place the list was left at, with what was unread there; what came since is unread as well. False: there
  /// is none.
  public func goBack() -> Bool {
    guard let left = placeLeft, let anchor = anchor(for: left) else { return false }
    placeLeft = nil
    unread.takeOver(left.unread)
    recount()
    requestRestore(anchor, holdsPosition: true)
    return true
  }

  /// A row that went since has the next older post in its place.
  private func anchor(for left: PlaceLeft) -> TimelineAnchor? {
    if index(of: left.anchor.rowID) != nil { return left.anchor }
    guard let place = left.order else { return nil }
    return rows.first { order($0.id).map { place < $0 } ?? false }.map { TimelineAnchor(rowID: $0.id, offset: 0) }
  }
}
