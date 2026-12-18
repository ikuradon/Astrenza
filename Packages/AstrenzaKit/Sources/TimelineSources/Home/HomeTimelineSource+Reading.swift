import Foundation
import HomeTimeline
import NostrKit
import TimelineRows

/// The reading position (decision 0002, UX-2 "Reading position and unread badge"): the relaunch restore, the position
/// to save, and the unread badge's jump to the newest post.
extension HomeTimelineSource {
  /// Restores a saved reading position once the first page's rows apply (call after `start(_:context:cut:)`), holding
  /// the restored post until the user first touches or scrolls the list (`HomeRestore.anchor(in:offByOne:)` picks the
  /// post); the posts above the saved read marker are unread.
  public func restore(_ restore: HomeRestore) {
    if let marker = restore.marker { unread.setMarker(marker) }
    guard let anchor = restore.anchor(in: materializer, offByOne: mutant == .restoreOffByOne) else { return }
    requestRestore(anchor, holdsPosition: true)
    restoreRequest = restore
  }

  /// A relaunch restore whose post a deletion removed before its row showed (it never will, and the list reports no
  /// reading position while the restore waits): once the first page applied (`restore(_:)` follows `start`, so every
  /// tick after it), it moves to the nearest older post that has a row, at the ruler (`HomeRestore`'s fallback, among
  /// the posts shown: one still waiting as a late insert has no row; at the saved offset for a rebuild), else the oldest
  /// post shown; it is dropped only
  /// when no post has a row.
  func retargetGoneRestore() {
    guard let anchor = pendingRestore, pendingRestoreHolds, index(of: anchor.rowID) == nil,
      let id = EventID(hex: anchor.rowID.rawValue), materializer.post(id) == nil
    else { return }
    let shown = rows.compactMap { row in
      savablePost(row.id) != nil ? order(row.id).map { (id: row.id, order: $0) } : nil
    }
    let through = restoreRequest?.through
    guard let row = shown.first(where: { post in through.map { $0 < post.order } ?? false })?.id ?? shown.last?.id
    else {
      didRestore()
      return
    }
    let restore = restoreRequest
    requestRestore(TimelineAnchor(rowID: row, offset: restore?.replacementOffset ?? 0), holdsPosition: true)
    restoreRequest = restore
  }

  /// The position to save, with the read marker (`nil` before the list reported a reading position): the post the list
  /// reported, at its reported offset where it shows there (`shownPost(_:)`); or, when the reading position is a row
  /// that is not saved (a gap row, or a post whose deletion waits under R11), the post next to it where the list shows it
  /// now, else at the ruler (`placedPost(near:)`).
  public var savedPosition: HomeSavedPosition? {
    let anchor = readingAnchor
    let current =
      anchor.flatMap { savablePost($0.rowID) == nil && mutant != .gapAnchorStale ? placedPost(near: $0.rowID) : nil }
    return (current ?? readPost.map(shownPost)).map {
      HomeSavedPosition(post: $0.id, offset: Double($0.offset), marker: unread.marker)
    }
  }

  /// The reported post at its reported offset where the list shows some of it there now, else at the ruler, where a
  /// relaunch puts a post saved where none of it shows. The list reports the post it holds (a relaunch's restored post,
  /// until the first touch) at the offset it was restored to, and that post can shrink above the ruler while another
  /// post shows below it, or a deletion of those waits under R11. Checked when the position is saved, not when it is
  /// reported: the list keeps holding the post where it is. The `heldOffScreen` mutant keeps the reported offset.
  func shownPost(_ post: (id: EventID, offset: CGFloat)) -> (id: EventID, offset: CGFloat) {
    let row = Self.rowID(post.id)
    guard mutant != .heldOffScreen, let rowPlacement, rowPlacement.rulerOffset(of: row) != nil,
      !rowPlacement.shows(row, atRulerOffset: post.offset)
    else { return post }
    return (post.id, 0)
  }

  /// The post a row shows, if it is saved as a reading position: shown and still stored (not a gap row, nor a post
  /// whose deletion waits under R11, which a relaunch would not show).
  func savablePost(_ id: TimelineRowID) -> EventID? {
    guard let order = order(id), materializer.post(order.id) != nil else { return nil }
    return order.id
  }

  /// The post saved for the row `id`, which is not saved itself: the nearest savable post below it, else (the row
  /// closes the loaded window) the nearest above it; at its offset in the list's layout now, never one reported
  /// earlier, where it shows there. Where none of it shows (the post above a post being read whose deletion waits, with
  /// that post's top at or above the ruler), at the ruler: the place the removal gives it when it applies, and a place
  /// that shows it after a relaunch, where the saved offset would show no post. `nil` without a list or a savable post.
  /// The `substituteOffScreen` mutant keeps the offset where none of the post shows.
  func placedPost(near id: TimelineRowID) -> (id: EventID, offset: CGFloat)? {
    guard let rowPlacement, let index = index(of: id) else { return nil }
    let ids = rowIDs
    let below = ids[(index + 1)...].lazy.compactMap { row in self.savablePost(row).map { (row, $0) } }.first
    let above = ids[..<index].reversed().lazy.compactMap { row in self.savablePost(row).map { (row, $0) } }.first
    guard let (row, post) = below ?? above, let offset = rowPlacement.rulerOffset(of: row) else { return nil }
    let shows = mutant == .substituteOffScreen || rowPlacement.shows(row, atRulerOffset: offset)
    return (post, shows ? offset : 0)
  }

  /// The unread badge's tap: acknowledges "N new", ends a deceleration, and asks the next tick for the jump (after the
  /// top posts the momentum held are shown).
  public func jumpToNewest() {
    acknowledgeNewPosts()
    jumpRequested = true
    growthHold?.stopMomentum()
  }
}
