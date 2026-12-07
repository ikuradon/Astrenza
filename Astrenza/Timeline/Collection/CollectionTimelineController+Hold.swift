import TimelineSpikeKit
import UIKit

/// The momentum hold (plan 4.5 c, owner decision): while the list decelerates after a fling, a row near
/// the screen does not resize. Resizing a visible hosting cell mid-deceleration makes the scroll view skip
/// its next deceleration step (a one-frame stutter). Its growth waits in the store and applies, compensated,
/// in one batch in the first frame after the momentum ends. Rows that never come near the screen during
/// the momentum keep resizing at once (compensated).
///
/// The decision is tied to the momentum, not to the frame: a row whose growth was held once stays held
/// until the momentum ends, even after it scrolls away from the screen (a per-frame decision would apply
/// the held growth mid-deceleration as soon as the row left the band).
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

  /// Whether growth of `id` waits: during a momentum, a row inside the hold band is held and latched; a
  /// latched row stays held wherever it is until the momentum ends.
  mutating func holds(_ id: TimelineRowID, inBand: Bool) -> Bool {
    guard isActive else { return false }
    if perFrame { return inBand }
    if heldRows.contains(id) { return true }
    guard inBand else { return false }
    heldRows.insert(id)
    return true
  }
}

extension CollectionTimelineController: TimelineGrowthHold {
  /// Rows within this distance of the visible region (the collection view's bounds, which reach under the
  /// bars) are in the hold band.
  static let growthHoldMargin: CGFloat = 50

  func pollMomentum() -> GrowthHoldRelease? {
    guard let collectionView else { return nil }
    // Polled, not taken from the delegate: `isDecelerating` is the state UIKit scrolls with.
    let release = momentum.poll(decelerating: collectionView.isDecelerating, tracking: collectionView.isTracking)
    if let release { log("holdRelease", detail: release.rawValue) }
    return release
  }

  func holds(_ id: TimelineRowID) -> Bool {
    let held = momentum.holds(id, inBand: isInHoldBand(id))
    if held { log("hold", rows: [id]) }
    return held
  }

  var releasesPerFrame: Bool { momentum.perFrame }

  var isDecelerating: Bool {
    guard let collectionView else { return false }
    return collectionView.isDecelerating && !collectionView.isTracking
  }

  /// The row's layout frame intersects the visible region widened by `growthHoldMargin`.
  private func isInHoldBand(_ id: TimelineRowID) -> Bool {
    guard let collectionView, layout.count == ids.count, let index = indexByID[id] else { return false }
    let band = collectionView.bounds.insetBy(dx: 0, dy: -Self.growthHoldMargin)
    return layout.frame(of: index).intersects(band)
  }
}
