import TimelineSources
import UIKit

/// What UIKit reports of the list's scrolling: who moved it, and which of its own animations ended.
extension CollectionTimelineController: UICollectionViewDelegate {
  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    defer { lastScrollOffsetY = scrollView.contentOffset.y }
    wakeFrames()
    guard !isAdjusting else { return }
    log("scroll")
    // An offset change with no finger and no momentum is no user's scroll (an inset change, a clamp); a scroll-to-top
    // tap ended the reference at the tap (`scrollViewShouldScrollToTop`).
    let motion = scrollMotion
    let byUser = motion.map { $0.tracking || $0.decelerating } == true
    restoredReferenceEnded(byUser ? .userScroll : .offsetChanged)
    endTapToken(motion?.tracking == true ? .tracking : motion?.decelerating == true ? .deceleration : .foreignOffset)
    if byUser {
      movedByUser = true
      goesToTop = false
      if !isAtTop { source.forgetPlaceLeft() }
    } else if goesToTop, isAtTop {
      goesToTop = false
      movedByUser = true
    } else if !isAtTop, !momentum.isClosing {
      endFollowing()
    }
    trimEndSpace()
    ensureMeasured()
    reportReadingAnchor()
    showLoadEnds()
    trackScrollDirection(scrollView)
    barFold?.moved(scrollView)
  }

  /// The user tapped the status bar: the list scrolls to its top, animated, with no finger and no momentum, so the
  /// offset changes that follow look like an inset change's. The tap itself is the user's scroll; ended here, no flag
  /// is left for a later offset change to misread when the list is already at its top.
  func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
    wakeFrames()
    if !isAtTop { source.leftForTop() }
    restoredReferenceEnded(.userScroll)
    endTapToken(.scrollToTop)
    // At its top already the list does not scroll, and `scrollViewDidScrollToTop` does not come.
    if isAtTop { movedByUser = true }
    return true
  }

  func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
    movedByUser = true
  }

  /// A drag began: the tap token ends even when the drag's first offset change comes later.
  func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
    landing = nil
    endTapToken(.tracking)
  }

  func scrollViewWillEndDragging(
    _ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>
  ) {
    landing = targetContentOffset.pointee.y
  }

  /// The insets changed (the band of a refresh, the bars): the reader's place is no longer the one they tapped in.
  func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
    endTapToken(.foreignOffset)
  }

  func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    if !decelerate { scrollDidStop() }
  }

  /// The list stopped decelerating: among them the bounce that took it back to its top after a refresh ended
  /// there during the bounce, which reports no scroll animation's end (`noteBandReturn()`).
  func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
    scrollDidStop()
    if mutant != .closingIgnoresBounceEnd { bandReturnRunning = false }
  }

  /// A scroll animation ended: among them the return to the list's top after a refresh ended
  /// there, which the hold waits for (`bandReturnRunning`).
  func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
    bandReturnRunning = false
  }
}
