import TimelineSources
import UIKit

/// How the list goes to a post it follows.
enum FollowMotion {
  /// UIKit's scroll animation: the app.
  case animated
  /// At once: the frame-stepped simulation, where nothing runs UIKit's animation.
  case jump
  /// Not at all: the simulated workloads, whose reader is at the top now and then while the checks keep one row in place
  /// through every change.
  case off
}

/// Following (spec H6, decision 0002 "Following"): once the user went to the very top of Home, the list scrolls to every
/// post that comes in above, until they scroll away. The one deliberate exception to the top insert rule, which keeps the
/// post being read; the insert itself still applies compensated, and the list then scrolls, so the batch's anchor, the
/// checks and the hold work as for any other insert.
///
/// Whether it follows is decided where a move of the user's ends (a drag, a fling, the status bar, the pill, a pull to
/// refresh whose band closed), never from the offset alone: a relaunch that restores the newest post rests at the top too
/// and must not follow. The one start without a move is a list that opens at its newest post (`opensAtNewest`): Home at a
/// first launch, and any other list, which stops once what it opened with came. Following ends when the user moves the
/// list, taps a load row or a picture, or the list leaves the screen or the app the foreground: hours later the list
/// would otherwise skip and mark read what came in meanwhile.
extension CollectionTimelineController {
  /// The first row's top is at the ruler, or below it (a refresh band). UIKit can rest a bounce a fraction of a point off.
  var isAtTop: Bool { rulerY <= 1 }

  /// The list rests at its top by the user's action, and nothing holds its changes: a new post may scroll in.
  var isFollowing: Bool {
    guard followsTop, !movedByUser, !refreshPending, !momentum.isHolding, let motion = scrollMotion else {
      return false
    }
    return !motion.tracking && !motion.decelerating
  }

  /// Decides, at the start of every momentum poll, whether the user's last move ended at the top. Before the poll releases
  /// what the momentum held, so posts held by a fling to the top scroll in; a refresh's band is waited out and judged a
  /// poll later, after what it held applied: a pull keeps the place when it brought posts.
  func settleFollow(decelerating: Bool, tracking: Bool) {
    guard movedByUser, !tracking, !decelerating, !refreshPending, !momentum.isClosing else { return }
    movedByUser = false
    followsTop = source.followsNewest && followMotion != .off && isAtTop
    if followsTop { source.reachedNewest() }
  }

  /// Scrolls to the newest post when posts came in above a list that follows: after their batch, or once the finger that
  /// was on the list then lifted. Every post counts as read at once, so the pill never flashes. The scroll is UIKit's own,
  /// guarded like its return to the top after a refresh (`momentum.beginClosing()`): what arrives meanwhile waits for its
  /// end instead of being compensated under it. Farther than a screen it jumps: the rows on the way are not measured.
  func followNewest() {
    guard isFollowing else { return }
    defer { if !source.followsNewest, !source.opensAtNewest { followsTop = false } }
    guard !isAtTop, source.pendingRestore == nil, let collectionView else { return }
    source.reachedNewest()
    log("follow", delta: -rulerY)
    let top = -barInsets.top
    if followMotion == .animated, !UIAccessibility.isReduceMotionEnabled, rulerY <= collectionView.bounds.height {
      momentum.beginClosing()
      bandReturnRunning = true
      collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: top), animated: true)
    } else {
      setOffsetY(top)
      ensureMeasured()
      setOffsetY(top)
      reportReadingAnchor()
    }
  }

  func endFollowing() {
    followsTop = false
    movedByUser = false
  }

  /// A picture opens over the list, which does not leave the screen for it: posts that came in under it would scroll in
  /// and count as read unseen.
  func pictureTapped(_ item: MediaViewerItem) {
    endFollowing()
    openMedia.handler(item)
  }
}
