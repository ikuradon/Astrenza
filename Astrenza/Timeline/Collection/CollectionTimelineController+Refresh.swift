import UIKit

/// Pull-to-refresh with the standard iOS refresh control (decision 0002, owner's M2b-0u look). Pulling the list
/// down past the control's threshold refreshes the source, which shows what waits under rule R11 (a real source
/// also fetches the newest page); the control stops refreshing once what waited at the pull is shown, the source's
/// refresh ended (`TimelineSource.isRefreshing`) and what it brought has applied (`hasUnappliedChanges`), in Home the
/// posts between two shown ones too. A change that arrives after that and waits under R11 does not keep it spinning.
/// While it refreshes, UIKit adds the control's height to the content inset; the ruler does not include that inset
/// (`rulerY` reads `barInsets`), so the inset change moves no anchor, and what the refresh applies is compensated like
/// any batch: the post being read does not move, and the band the control opened above it shows the new posts' end.
/// A control that ends with its band shown, whole (nothing landed, the refresh failed, or what it brought waits under
/// R11) or in part (a scroll left part of it, or what landed was shorter than it), closes that band as UIKit takes the
/// list back to the content's top; until that return ended, the hold keeps every top insert, gap load and height
/// change (`MomentumLatch.beginClosing()`), which then applies, compensated, in one batch.
///
/// Also the pill's scroll direction: it hides while the user scrolls the list down (towards older posts).
extension CollectionTimelineController {
  func installRefreshControl() {
    guard let collectionView else { return }
    let control = UIRefreshControl()
    control.accessibilityIdentifier = "timeline.refreshControl"
    control.addTarget(self, action: #selector(refreshControlDidTrigger), for: .valueChanged)
    control.showPlanet { [weak self] in self?.profileTop?.hasBannerPicture == true }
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
    // Ended with the list away from the top of its fully open band (a top insert's compensation or a scroll took it
    // there), UIKit's control keeps its spinner turning out of view until it shows again: a new control, not
    // refreshing, has no animation and adds no inset.
    let awayFromTop = collectionView.contentOffset.y > -collectionView.adjustedContentInset.top + 1
    control.endRefreshing()
    // The end removed the band's inset at once. Whatever the list still shows above the content's top now, the whole
    // band or the part a scroll or rows shorter than the band left (replaced control or not), UIKit takes back to the
    // content's top: by its own animation, which sets each frame's offset from where it started, so a batch
    // compensated meanwhile would be undone by the next frame and the post being read would move by its rows; or,
    // when the list still bounces after the pull's lift, by that bounce. The hold keeps every change until that return
    // ended. Not decided from the top with the band (where the control is replaced): a band partly shown there
    // returns too. Not ended without the animation instead: the band would vanish in one frame, a jump. A list at or
    // below the content's top has no return to wait for.
    let returns = mutant == .partialBandNotHeld ? !awayFromTop : isAboveContentTop
    if awayFromTop { installRefreshControl() }
    guard returns, mutant != .bandClosingNotHeld else { return }
    momentum.beginClosing()
    bandReturnRunning = false
    noteBandReturn()
    log("holdClosing")
  }

  /// Notes whether UIKit runs its own return to the list's top now (`bandReturnRunning`), at the control's end and at
  /// the lift of a finger while the band closes. It does when the list is above its top with no finger on it and no
  /// deceleration, and ends it with `scrollViewDidEndScrollingAnimation`. A bounce that is running (after the pull's
  /// lift, or after a finger lifted above the top) carries the list to its top instead and ends with
  /// `scrollViewDidEndDecelerating`, with no scroll animation: the momentum and the offset hold it. With a finger on
  /// the list the return starts at its lift (UIKit's bounce, or its animation, which the lift notes). The
  /// `bandReturnFromOffset` mutant never notes the animation (the release then reads the offset alone); the
  /// `closingIgnoresBounceEnd` mutant also notes it during a bounce and keeps it past the bounce's end.
  func noteBandReturn() {
    guard mutant != .bandReturnFromOffset, let motion = scrollMotion, !motion.tracking, isAboveContentTop else {
      return
    }
    if motion.decelerating && mutant != .closingIgnoresBounceEnd { return }
    bandReturnRunning = true
  }

  // MARK: Scroll direction

  /// User motion only (a finger or a momentum; a compensation never gets here): content moving up is the user
  /// scrolling down.
  func trackScrollDirection(_ scrollView: UIScrollView) {
    guard let motion = scrollMotion, motion.tracking || motion.decelerating else { return }
    let delta = scrollView.contentOffset.y - lastScrollOffsetY
    guard abs(delta) > 0.5 else { return }
    goesDown = delta > 0
    if let scrollDirection, scrollDirection.isScrollingDown != goesDown { scrollDirection.isScrollingDown = goesDown }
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
