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
/// anchor.
///
/// Not held (accepted by the owner, decision 0002): an older page appended below the last row (none exists in
/// the spike), the "N new" count (no layout: the store counts a top insert on arrival, held or not), and,
/// because it changes no height a row was shown with, the first measurement of a row that comes within a screen
/// of the viewport (`ensureMeasured()`), which replaces the layout's estimate before the row is on screen and
/// only for rows never measured; measured rows are re-measured only while the list rests (`measureAhead()`).
///
/// The decision is tied to the momentum, not to the frame: growth held once stays held until the
/// momentum ends. The `perFrameHold` mutant restores the earlier per-frame rule (hold only rows within
/// `growthHoldMargin` of the screen, release as soon as a row leaves that band).
struct MomentumLatch: Sendable, Equatable {
  /// Per-frame release instead of the latch (the `perFrameHold` probe sensitivity mutant).
  let perFrame: Bool
  /// A momentum is in progress: it began when the list was seen decelerating with no finger on it.
  private(set) var isActive = false
  /// Rows whose growth was held in this momentum.
  private(set) var heldRows: Set<TimelineRowID> = []

  init(perFrame: Bool = false) {
    self.perFrame = perFrame
  }

  /// Polled once per store tick with the scroll view's state. The momentum ends when the list no longer
  /// decelerates (`stopped`) or a touch began (`touch`); everything held is then released.
  mutating func poll(decelerating: Bool, tracking: Bool) -> GrowthHoldRelease? {
    if isActive && (!decelerating || tracking) {
      isActive = false
      heldRows.removeAll()
      return tracking ? .touch : .stopped
    }
    if !isActive && decelerating && !tracking { isActive = true }
    return nil
  }

  /// Whether growth of `id` waits: during a momentum every row's growth is held and latched until the
  /// momentum ends. The mutant decides per frame from `inBand` (evaluated only for the mutant).
  mutating func holds(_ id: TimelineRowID, inBand: () -> Bool) -> Bool {
    guard isActive else { return false }
    if perFrame { return inBand() }
    heldRows.insert(id)
    return true
  }

  /// Whether a top insert or gap load waits: during a momentum, always (the per-frame mutant too).
  var holdsStructure: Bool { isActive }
}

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
    if motion.tracking { restoredReferenceEnded("touch") }
    // A late change dropped without a batch ends a pending refresh here (its next tick).
    endRefreshingWhenShown()
    let release = momentum.poll(decelerating: motion.decelerating, tracking: motion.tracking)
    if let release { log("holdRelease", detail: release.rawValue) }
    // A rebuild held during the momentum applies once the list no longer coasts, before the store's batch.
    if let heldRebuild, !momentum.isActive, !isDecelerating { rebuild(to: heldRebuild) }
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

  func stopMomentum() {
    guard let collectionView else { return }
    log("stopMomentum")
    (momentumSource ?? collectionView).stopDecelerating()
  }

  var scrollState: GrowthHoldScrollState {
    guard let motion = scrollMotion else { return .atRest }
    return GrowthHoldScrollState(decelerating: motion.decelerating, tracking: motion.tracking)
  }

  /// Rule R11: a late insert's boundary, or a late removal's row, lies inside the collection view's bounds, which
  /// reach under the translucent bars. The `r11Ignored` mutant reports every position off screen.
  func isOnScreen(_ position: TimelineLatePosition) -> Bool {
    guard mutant != .r11Ignored, let collectionView, layout.count == ids.count else { return false }
    let bounds = collectionView.bounds
    guard let row = position.rowID else {
      // The top of the content (above the first row).
      let top = ids.isEmpty ? 0 : layout.top(of: 0)
      return top > bounds.minY && top < bounds.maxY
    }
    guard let index = indexByID[row] else { return false }
    let frame = layout.frame(of: index)
    switch position {
    case .below, .top: return frame.maxY > bounds.minY && frame.maxY < bounds.maxY
    case .row: return frame.maxY > bounds.minY && frame.minY < bounds.maxY
    }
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
