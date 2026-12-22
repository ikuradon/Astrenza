import TimelineSources

/// The overlays above the list, tapped: the unread badge and the pill of new and waiting posts. The taps go through the
/// list, not straight to its source: they change what the reader sees, so they end the list's tap token
/// (`endTapToken(_:)`) at the tap. The change itself applies a tick or more later, and a fill waiting for its own tick
/// applies before it.
extension CollectionTimelineController {
  /// The unread badge's tap: jumps to the newest post.
  func unreadBadgeTapped() {
    endTapToken(.jump)
    source.jumpToNewest()
  }

  /// The pill's tap: acknowledges the new posts and shows the late inserts and removals waiting under rule R11.
  func pendingPillTapped() {
    endTapToken(.showWaiting)
    source.acknowledgeNewPosts()
    source.showWaitingChanges()
  }
}

/// The list the SwiftUI overlays above it tell their taps.
@MainActor
final class TimelineOverlayTarget {
  weak var list: CollectionTimelineController?
}
