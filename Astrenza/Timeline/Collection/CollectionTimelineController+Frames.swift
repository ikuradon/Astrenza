import TimelineSources
import UIKit

/// The frames of the list go slow while it stands still and nothing arrives (`FrameRest`, decision 0018). The list tells
/// them of whatever moves it: a finger that comes down on it, any change of its offset (a drag, a script, a keyboard,
/// VoiceOver, the status bar) and any new layout. What arrives, its source tells them.
extension CollectionTimelineController {
  func wakeFrames() {
    source.wakeFrames()
    aheadRest.wake()
  }

  /// No finger, no momentum and no animation moves the list, and no poll has anything left to end: the hold, a refresh,
  /// a rebuild that waits, where the user's last move ended.
  var isAtRest: Bool {
    scrollState == .atRest && !momentum.isHolding && !bandReturnRunning && !refreshPending && heldRebuild == nil
      && !movedByUser && pull?.isHeld != true && collectionView?.isScrollAnimating != true
  }
}
