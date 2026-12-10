import CoreGraphics
import HomeTimeline

/// The reading position (decision 0002, UX-2 "Reading position and unread badge"): the relaunch restore, the position
/// to save, and the unread badge's jump to the newest post.
extension HomeTimelineSource {
  /// Restores a saved reading position once the first page's rows apply (call after `start(_:context:cut:)`), holding
  /// the restored post until the user first touches or scrolls the list (`HomeRestore.anchor(in:offByOne:)` picks the
  /// post); the posts above the saved read marker are unread.
  func restore(_ restore: HomeRestore) {
    if let marker = restore.marker { unread.setMarker(marker) }
    guard let anchor = restore.anchor(in: materializer, offByOne: mutant == .restoreOffByOne) else { return }
    requestRestore(anchor, holdsPosition: true)
  }

  /// The position to save: the last post the list reported as the reading position (`nil` before it reported one),
  /// with the read marker.
  var savedPosition: HomeSavedPosition? {
    readPost.map { HomeSavedPosition(post: $0.id, offset: Double($0.offset), marker: unread.marker) }
  }

  /// The unread badge's tap: acknowledges "N new", ends a deceleration, and asks the next tick for the jump (after the
  /// top posts the momentum held are shown).
  func jumpToNewest() {
    acknowledgeNewPosts()
    jumpRequested = true
    growthHold?.stopMomentum()
  }
}
