import TimelineSources

/// The overlay above the list, tapped: the unread pill. The tap goes through the list, not straight to its source: it
/// changes what the reader sees, so it ends the list's tap token (`endTapToken(_:)`) at the tap. The jump itself applies
/// a tick or more later, and a fill waiting for its own tick applies before it.
extension CollectionTimelineController {
  /// The pill's tap: goes to the newest post, and follows from there (`+Follow`).
  func unreadPillTapped() {
    endTapToken(.jump)
    jumpsToNewest = true
    source.jumpToNewest()
  }
}

/// The list the SwiftUI overlay above it tells its taps.
@MainActor
final class TimelineOverlayTarget {
  weak var list: CollectionTimelineController?
}
