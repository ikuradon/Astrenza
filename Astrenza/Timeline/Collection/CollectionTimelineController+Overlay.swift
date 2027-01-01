import TimelineSources

/// The overlay above the list, tapped: the unread pill. The tap goes through the list, not straight to its source: it
/// changes what the reader sees, so it ends the list's tap token (`endTapToken(_:)`) at the tap. The jump itself applies
/// a tick or more later, and a fill waiting for its own tick applies before it.
extension CollectionTimelineController {
  /// The pill's tap: goes to the newest post, and follows from there (`+Follow`).
  func unreadPillTapped() {
    if !isAtTop { source.leftForTop() }
    endTapToken(.jump)
    jumpsToNewest = true
    source.jumpToNewest()
  }
}

/// Its tab tapped while it is shown (docs/spec.md, "Tabs").
extension CollectionTimelineController: ListOfTab {
  /// iOS takes the list to its top, as for a tap on the status bar, but tells its delegate nothing of it. At the top the
  /// tap leads back to the place the list was last left for its top.
  func tabTapped() {
    wakeFrames()
    guard isAtTop else {
      // Tapped again on the way there, it stays the place it was left at.
      if !goesToTop { source.leftForTop() }
      restoredReferenceEnded(.userScroll)
      endTapToken(.scrollToTop)
      goesToTop = true
      return
    }
    goesToTop = false
    // Not in the tap, where iOS would take the list to its top again.
    Task { if !source.goBack() { movedByUser = true } }
  }
}

/// The list the SwiftUI overlay above it tells its taps.
@MainActor
final class TimelineOverlayTarget {
  weak var list: CollectionTimelineController?
}
