import CoreGraphics
import Foundation
import TimelineSpikeKit

/// The reading position every timeline implementation must keep (plan 4.5 b).
///
/// Contract for implementations (binding for the spike):
/// - The anchor is the top anchor (rule R6, `AnchorPicker.topAnchor`): the row containing
///   `TimelineViewport.rulerY` while more than half of it is visible (of its own height or of the visible
///   area's), else the next visible row (the containing row when none is). `offset` is the row top minus
///   the ruler.
/// - After any batch (`TimelineApplyBatch`): resolves, unclamped growth, top inserts, gap load, expand,
///   mute dimming, or a Dynamic Type change, the anchor row's top must stay at `rulerY + offset` within
///   1 pt on every rendered frame, transients included, also during drag and deceleration.
/// - `TimelineStore.pendingRestore`, when set, must be applied before the first frame that shows the
///   anchor row; then call `TimelineStore.didRestore()`.
/// - Implementations report the current anchor through `TimelineStore.readingAnchor` (at least when
///   scrolling ends) so it can be persisted.
struct TimelineAnchor: Hashable, Codable, Sendable {
  var rowID: TimelineRowID
  /// Row top minus the viewport ruler, in points.
  var offset: CGFloat
}

/// Visible region of the list in window coordinates, shared by the probe and all implementations.
struct TimelineViewport: Hashable, Sendable {
  /// Fixed y the anchor offset is measured from: the top of the list's safe area.
  var rulerY: CGFloat
  var minY: CGFloat
  var maxY: CGFloat

  static let zero = TimelineViewport(rulerY: 0, minY: 0, maxY: 0)

  var probeViewport: ProbeViewport {
    ProbeViewport(minY: Double(minY), maxY: Double(maxY))
  }
}

/// Scripted-scroll contract (binding for every implementation): the probe's only way to scroll the list.
///
/// The harness calls `TimelineStore.requestScroll(by:)`; the store delivers the request in the next
/// `TimelineApplyBatch` (`scrollRequests`), together with every other change of that frame, to every apply
/// observer (`TimelineStore.addApplyObserver`; SwiftUI implementations register one too). The
/// implementation must:
/// - move its content by exactly `delta` points (positive = the content moves up, the user reads further
///   down) through its own supported scrolling API (`UICollectionView`: `contentOffset`; SwiftUI:
///   `ScrollPosition.scrollTo(y:)` relative to the offset it tracks with `onScrollGeometryChange`), within
///   the same UI update in which the batch is applied, so that it is part of that update's commit,
///   together with any anchor compensation of the same batch;
/// - apply the delta unrounded (the harness sends whole device pixels) and never animate it;
/// - call `TimelineStore.didApplyScroll(_:)` with the request id in that same update.
///
/// The probe judges the anchor against the requested deltas, measured in window geometry. The harness
/// never sends a request while a finger is down or the list is decelerating.
struct TimelineScrollRequest: Hashable, Sendable {
  let id: Int
  /// Points; positive = content moves up. Whole device pixels.
  let delta: CGFloat
}

/// One coalesced apply: everything that changed in one display frame. Exactly one batch per frame.
struct TimelineApplyBatch: Sendable {
  /// Display-link timestamp of the frame.
  let time: Double
  /// Row order after the apply.
  let rowIDs: [TimelineRowID]
  /// Rows inserted in this apply (top inserts and gap fills).
  let insertedIDs: [TimelineRowID]
  /// Rows removed in this apply (a loaded gap row).
  let removedIDs: [TimelineRowID]
  /// Rows whose presentation state changed (reconfigure these).
  let updatedIDs: Set<TimelineRowID>
  /// Rows whose height is expected to change: scheduled growth in points, or `nil` when the amount
  /// is not known up front (user-started expand).
  let heightChanges: [TimelineRowID: Double?]
  /// Scripted scroll to apply in this update (see `TimelineScrollRequest`), in request order.
  var scrollRequests: [TimelineScrollRequest] = []
  /// Ids of the tagged mutations applied in this batch (`TimelineStore.enqueue(_:request:)`), in order.
  var requestIDs: [Int] = []
  /// The gap rows whose loads this batch applies (UX-3; a row may leave in it), in order. When one is the row the list
  /// keeps in place, the nearest row above it that stays is kept instead, so the post read above the gap stays and the
  /// loaded posts push the gap row down (decision 0002, "Gap load").
  var filledGaps: [TimelineRowID] = []

  /// The first of `filledGaps` (one per batch in the logs).
  var filledGap: TimelineRowID? {
    get { filledGaps.first }
    set { filledGaps = newValue.map { [$0] } ?? [] }
  }

  var changesLayout: Bool {
    !insertedIDs.isEmpty || !removedIDs.isEmpty || !heightChanges.isEmpty
  }

  /// Rows whose layout changes in this batch (inserted, removed, height changed).
  var layoutChangedRows: [TimelineRowID] {
    insertedIDs + removedIDs + heightChanges.keys.sorted { $0.rawValue < $1.rawValue }
  }

  /// Sum of the scripted scroll deltas of this batch.
  var scrollDelta: CGFloat { scrollRequests.reduce(0) { $0 + $1.delta } }
}
