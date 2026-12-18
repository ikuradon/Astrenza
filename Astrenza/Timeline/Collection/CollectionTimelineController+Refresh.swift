import UIKit

/// Pull-to-refresh with the standard iOS refresh control (decision 0002, owner's M2b-0u look). Pulling the list
/// down past the control's threshold refreshes the source, which shows what waits under rule R11 (a real source
/// also fetches the newest page); the control stops refreshing once what waited at the pull is shown, the source's
/// refresh ended (`TimelineSource.isRefreshing`) and what it brought has applied (`hasUnappliedChanges`). A change
/// that the refresh brings and that waits under R11 does not keep it spinning: it stays waiting, counted in the pill.
/// While it refreshes, UIKit adds the control's height to the content inset; the ruler does not include that inset
/// (`rulerY` reads `barInsets`), so the inset change moves no anchor, and what the refresh applies is compensated like
/// any batch: the post being read does not move, and the band the control opened above it shows the new posts' end.
/// A control that ends at the list's top (nothing landed, the refresh failed, or what it brought waits under R11)
/// closes its band as UIKit animates the list back to its top; until that return ended, the hold keeps every top
/// insert, gap load and height change (`MomentumLatch.beginClosing()`), which then applies, compensated, in one batch.
///
/// Also the pill's scroll direction: it hides while the user scrolls the list down (towards older posts).
extension CollectionTimelineController {
  func installRefreshControl() {
    guard let collectionView else { return }
    let control = UIRefreshControl()
    control.accessibilityIdentifier = "timeline.refreshControl"
    control.addTarget(self, action: #selector(refreshControlDidTrigger), for: .valueChanged)
    collectionView.refreshControl = control
  }

  /// The control's `valueChanged` (the pull passed its threshold).
  @objc func refreshControlDidTrigger() {
    log("refresh", detail: "waiting \(source.waitingLateCount)")
    refreshPending = true
    source.refresh()
    endRefreshingWhenShown()
  }

  /// Ends the refresh once the pull's request to show what waits was handled (nothing waited, or the tick that shows
  /// it ran), the source's refresh ended and nothing it received is still to apply, whatever waits under R11 since
  /// (when it starts, after every batch, and in every tick's momentum poll). Why not as soon as the refresh ended: the
  /// rows it brought apply in the next tick, after that tick's momentum poll. Ended first, at the list's top, UIKit
  /// takes the offset back to the content's top while those rows land, and the post being read moves down by them.
  /// Applied first, their compensation scrolls the list away from its top, and the end moves nothing.
  func endRefreshingWhenShown() {
    let showing = source.showsWaitingRequested && source.waitingLateCount > 0
    let landing = mutant != .refreshEndsBeforeRows && source.hasUnappliedChanges
    guard refreshPending, !showing, !landing, !source.isRefreshing else { return }
    refreshPending = false
    guard let collectionView, let control = collectionView.refreshControl else { return }
    // Ended with the list away from its top (a top insert's compensation scrolled it there), UIKit's control keeps
    // its spinner turning out of view until it shows again: a new control, not refreshing, has no animation and adds
    // no inset. Rows that landed together shorter than the band would leave the list inside it, above the content's
    // top once the inset is gone, with neither case's handling fitting; not handled, because no row that lands at the
    // top is that short (the shortest post row is taller than the band).
    let awayFromTop = collectionView.contentOffset.y > -collectionView.adjustedContentInset.top + 1
    control.endRefreshing()
    if awayFromTop {
      installRefreshControl()
    } else if mutant != .bandClosingNotHeld {
      // Ended at the top, UIKit removes the band's inset at once and animates the offset back to the content's top,
      // setting each frame's offset from where it started: a batch compensated meanwhile would be undone by the next
      // frame, and the post being read would move by its rows. The hold keeps every change until that return ended
      // (`bandReturnRunning`). Not ended without the animation instead: the band would vanish in one frame, a jump.
      momentum.beginClosing()
      bandReturnRunning = isAboveContentTop && !(scrollMotion?.tracking ?? false)
      log("holdClosing")
    }
  }

  // MARK: Scroll direction

  /// User motion only (a finger or a momentum; a compensation never gets here): content moving up is the user
  /// scrolling down.
  func trackScrollDirection(_ scrollView: UIScrollView) {
    guard let scrollDirection, let motion = scrollMotion, motion.tracking || motion.decelerating else { return }
    let delta = scrollView.contentOffset.y - lastScrollOffsetY
    guard abs(delta) > 0.5 else { return }
    let down = delta > 0
    if scrollDirection.isScrollingDown != down { scrollDirection.isScrollingDown = down }
  }

  /// The list stopped: the pill shows again.
  func scrollDidStop() {
    if scrollDirection?.isScrollingDown == true { scrollDirection?.isScrollingDown = false }
  }
}

/// Whether the user scrolls the list down now (the pill hides meanwhile).
@MainActor
@Observable
final class TimelineScrollDirection {
  var isScrollingDown = false
}
