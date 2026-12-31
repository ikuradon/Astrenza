import UIKit

/// A pull to refresh (`ListPull`, decision 0002 "Home on the account's sync"). A finger lifted beyond the threshold
/// refreshes the source, which shows what waits under rule R11 (a real source also fetches the newest page); the pull
/// ends once what waited then is shown, the source's refresh ended (`TimelineSource.isRefreshing`) and what it brought
/// has applied (`hasUnappliedChanges`), in Home the posts between two shown ones too. A change that arrives after that
/// and waits under R11 does not keep it running.
///
/// While the finger pulls, also once more while the refresh runs, and until the list stands still after it, the hold
/// keeps every change: a post that came in above would close the space under the finger and take the pull away. For the
/// same reason a refresh does not end while a finger has the list in the space (`ListPull.isHeld`). While it runs, the
/// space (the band) is part of the content inset; the ruler does not include it (`rulerY` reads `barInsets`), so it moves
/// no anchor, and what the refresh applies is compensated like any batch: the post being read does not move, and the band
/// above it shows the new posts' end. A pull that ends with its band shown, whole (nothing landed, the refresh failed, or what it
/// brought waits under R11) or in part (a scroll left part of it, or what landed was shorter than it), closes that band
/// as the list goes back to the content's top; until that return ended, the hold keeps every top insert, gap load and
/// height change (`MomentumLatch.beginClosing()`), which then applies, compensated, in one batch.
///
/// Also the pill's scroll direction: it hides while the user scrolls the list down (towards older posts).
extension CollectionTimelineController {
  func installPull() {
    guard let collectionView else { return }
    let pull = ListPull(collectionView) { [weak self] in self?.refresh() }
    pull.motion = { [weak self] in self?.scrollMotion ?? (decelerating: false, tracking: false) }
    pull.isOnPicture = { [weak self] in self?.profileTop?.hasBannerPicture == true }
    pull.relays = source.pulls?.relays
    // It holds until the finger is off the list and the bounce is over: until the band stands open, or the list is back
    // at its top.
    pull.pulls = { [weak self] in self?.momentum.beginClosing() }
    self.pull = pull
  }

  /// The finger was lifted beyond the threshold, or somebody asked for it without a pull.
  private func refresh() {
    log("refresh", detail: "waiting \(source.waitingLateCount)")
    wakeFrames()
    refreshPending = true
    source.refresh()
    endRefreshingWhenShown()
  }

  /// Ends the refresh once the pull's request to show what waits was handled (nothing waited, or the tick that shows
  /// it ran), the source's refresh ended and nothing it received is still to apply, whatever waits under R11 since
  /// (when it starts, after every batch, and in every tick's momentum poll). Why not as soon as the refresh ended: the
  /// rows it brought apply in the next tick, after that tick's momentum poll. Ended first, at the list's top, the list
  /// would go back to the content's top while those rows land, and the post being read would move down by them. Applied
  /// first, their compensation scrolls the list away from its top, and the end moves nothing. A finger that has the list
  /// in the band is waited for, too: the lift ends the refresh.
  func endRefreshingWhenShown() {
    let showing = source.showsWaitingRequested && source.waitingLateCount > 0
    let landing = mutant != .refreshEndsBeforeRows && source.hasUnappliedChanges
    guard refreshPending, !showing, !landing, !source.isRefreshing, pull?.isHeld != true else { return }
    refreshPending = false
    guard let collectionView, let pull else { return }
    let showsWholeBand = collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 1
    guard pull.end() else { return }
    // The band is out of the inset now. Whatever the list still shows above the content's top, the whole band or the
    // part a scroll or rows shorter than the band left, closes as the list goes back to that top: by UIKit's scroll
    // animation, which sets each frame's offset from where it started, so a batch compensated meanwhile would be undone
    // by the next frame and the post being read would move by its rows; or, when the list still bounces after the pull's
    // lift, by that bounce. The hold keeps every change until that return ended. A list at or below the content's top
    // has no return to wait for.
    let returns = mutant == .partialBandNotHeld ? showsWholeBand : isAboveContentTop
    if returns, mutant != .bandClosingNotHeld {
      momentum.beginClosing()
      bandReturnRunning = false
      noteBandReturn()
      log("holdClosing")
    }
    pull.goBack()
  }

  /// Notes whether a scroll animation takes the list to its top now (`bandReturnRunning`), at the pull's end and at the
  /// lift of a finger while the band closes. It does when the list is above its top with no finger on it and no
  /// deceleration (`ListPull.goBack()`), and ends with `scrollViewDidEndScrollingAnimation`. A bounce that is running
  /// (after the pull's lift, or after a finger lifted above the top) carries the list to its top instead and ends with
  /// `scrollViewDidEndDecelerating`, with no scroll animation: the momentum and the offset hold it. When a finger takes
  /// the closing list the return starts at its lift. The `bandReturnFromOffset` mutant never notes the animation (the
  /// release then reads the offset alone); the `closingIgnoresBounceEnd` mutant also notes it during a bounce and keeps
  /// it past the bounce's end.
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
