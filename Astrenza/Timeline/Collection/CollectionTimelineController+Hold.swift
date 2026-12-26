import TimelineSources
import TimelineSpikeKit
import UIKit

/// The momentum hold (plan 4.5 c, owner decisions; decision 0002 "Hold"): while the list decelerates after a
/// fling, no row changes height and no row is inserted or removed. Resizing a row mid-deceleration makes the
/// scroll view skip its next deceleration step (a one-frame stutter), on screen or off it (an off-screen row
/// above the anchor shifts the content by its compensation). Every such change waits and applies, compensated,
/// in the first frame after the momentum ends: growth resolves, growth or expand mutations, top inserts and
/// gap loads in the store (one batch), and a Dynamic Type or width rebuild in the controller (`heldRebuild`,
/// in the same tick, before the batch). Rows scrolled into view mid-fling show their pre-growth state until
/// then; a fling that reaches the top stops at the rows it had, and held top inserts then apply above the
/// anchor, and scroll in where the list follows (`+Follow`).
///
/// The same while a finger pulls the list down past its top, until it stands still again, and while the band of a
/// refresh closes (`+Refresh`).
///
/// Not held (accepted by the owner, decision 0002): an older page appended below the last row (none exists in
/// the spike), the unread count (no layout: the source counts a top insert on arrival, held or not), and,
/// because it changes no height a row was shown with, the first measurement of a row that comes within a screen
/// of the viewport (`ensureMeasured()`), which replaces the layout's estimate before the row is on screen and
/// only for rows never measured; measured rows are re-measured only while the list rests (`measureAhead()`).
extension CollectionTimelineController: TimelineGrowthHold {
  /// The `perFrameHold` mutant's band: rows within this distance of the visible region (the collection
  /// view's bounds, which reach under the bars).
  static let growthHoldMargin: CGFloat = 50

  /// The scroll state the hold and the idle measuring read, in one place: the scroll view's deceleration and
  /// touch, polled (not taken from the delegate: `isDecelerating` is the state UIKit scrolls with). Nil
  /// without a list. The source is the collection view itself unless a test injects `momentumSource`.
  var scrollMotion: (decelerating: Bool, tracking: Bool)? {
    guard let collectionView else { return nil }
    let source: any TimelineMomentumSource = momentumSource ?? collectionView
    return (source.isDecelerating, source.isTracking)
  }

  func pollMomentum() -> GrowthHoldRelease? {
    guard let motion = scrollMotion else { return nil }
    if motion.tracking {
      restoredReferenceEnded(.touch)
      // The touch takes the list over from UIKit's return (it stops a running scroll animation; no test can time a
      // touch into the return to show it). A closing band holds until the lift either way, and the lift notes a
      // return again when the list is above its top.
      bandReturnRunning = false
    } else if trackedAtLastPoll && momentum.isClosing {
      // The finger lifted while the band closes: the list goes back to its top from here.
      noteBandReturn()
    }
    trackedAtLastPoll = motion.tracking
    pollTapToken(decelerating: motion.decelerating, tracking: motion.tracking)
    settleFollow(decelerating: motion.decelerating, tracking: motion.tracking)
    // A late change dropped without a batch ends a pending refresh here (its next tick).
    endRefreshingWhenShown()
    // The latch's own bound ends a closing band whose list rests, whatever UIKit reported: the app sent to the
    // background or the list taken out of its window during the return may report no end at all.
    let release = momentum.poll(
      decelerating: motion.decelerating, tracking: motion.tracking, returning: bandReturnRunning || isAboveContentTop,
      offset: Double(collectionView?.contentOffset.y ?? 0))
    if let release { log("holdRelease", detail: release.rawValue) }
    // The end space a coast left (`trimEndSpace()` waits while the list coasts), before the store's batch.
    trimEndSpace()
    // A rebuild held during the hold applies once the list no longer coasts, before the store's batch.
    if let heldRebuild, !momentum.isHolding, !isDecelerating { rebuild(to: heldRebuild) }
    followNewest()
    showLoadEnds()
    return release
  }

  func holds(_ id: TimelineRowID) -> Bool {
    guard !growsDuringMomentum else { return false }
    let held = momentum.holds(id) { isInHoldBand(id) }
    if held { log("hold", rows: [id]) }
    return held
  }

  /// The `insertsNotHeld` mutant applies top inserts and gap loads mid-deceleration (the rule before decision
  /// 0002).
  func holdsStructure() -> Bool {
    let held = mutant != .insertsNotHeld && momentum.holdsStructure
    if held { log("holdStructure") }
    return held
  }

  var releasesPerFrame: Bool { momentum.perFrame }

  /// The list shows space above its first row that no running refresh accounts for: a band that closes, or a pull past
  /// the top.
  var isAboveContentTop: Bool {
    guard let collectionView else { return false }
    return collectionView.contentOffset.y < -collectionView.adjustedContentInset.top - 0.001
  }

  func stopMomentum() {
    guard let collectionView else { return }
    log("stopMomentum")
    (momentumSource ?? collectionView).stopDecelerating()
  }

  var scrollState: GrowthHoldScrollState {
    guard let motion = scrollMotion else { return .atRest }
    return GrowthHoldScrollState(decelerating: motion.decelerating, tracking: motion.tracking)
  }

  /// Rule R11: a late insert's boundary, or a late removal's row, shows below the ruler (by more than the point
  /// `isAtTop` allows), down to the end of the list under the bottom bar. Not from the top of the collection view, which
  /// reaches under the top bar: a post restored at the ruler would keep everything that arrives next to it above waiting
  /// there, and nothing at or above the ruler moves the post being read. The `r11Ignored` mutant reports every position
  /// off screen.
  func isOnScreen(_ position: TimelineLatePosition) -> Bool {
    guard mutant != .r11Ignored, let collectionView, layout.count == ids.count else { return false }
    let (top, bottom) = (rulerY + 1, collectionView.bounds.maxY)
    guard let row = position.rowID else {
      // The top of the content (above the first row).
      let first = ids.isEmpty ? 0 : layout.top(of: 0)
      return first > top && first < bottom
    }
    guard let index = indexByID[row] else { return false }
    let frame = layout.frame(of: index)
    switch position {
    case .below, .top: return frame.maxY > top && frame.maxY < bottom
    case .row: return frame.maxY > top && frame.minY < bottom
    }
  }

  /// How far below the visible content the row begins, in screens (negative once its top shows).
  func screens(to row: TimelineRowID) -> Double? {
    guard let collectionView, layout.count == ids.count, let index = indexByID[row] else { return nil }
    let visible = collectionView.bounds.height - barInsets.top - barInsets.bottom
    guard visible > 0 else { return nil }
    return Double((layout.top(of: index) - rulerY - visible) / visible)
  }

  /// The row's layout frame intersects the visible region widened by `growthHoldMargin`.
  private func isInHoldBand(_ id: TimelineRowID) -> Bool {
    guard let collectionView, layout.count == ids.count, let index = indexByID[id] else { return false }
    let band = collectionView.bounds.insetBy(dx: 0, dy: -Self.growthHoldMargin)
    return layout.frame(of: index).intersects(band)
  }
}

/// Where the controller reads whether the list decelerates or is touched (`scrollMotion`). The app uses the
/// collection view (UIKit's own state); the frame-stepped container simulation injects a scripted source.
@MainActor
protocol TimelineMomentumSource: AnyObject {
  var isDecelerating: Bool { get }
  var isTracking: Bool { get }
  /// Ends a deceleration where the content is now.
  func stopDecelerating()
}

extension UIScrollView: TimelineMomentumSource {
  func stopDecelerating() {
    guard isDecelerating else { return }
    setContentOffset(contentOffset, animated: false)
  }
}
