import CoreGraphics
import Foundation
import TimelineSpikeKit

/// The reading position every timeline implementation must keep (plan 4.5 b).
///
/// Contract for implementations (binding for the spike):
/// - The anchor is the top anchor: the first row whose top is at or below `TimelineViewport.rulerY`,
///   else the row containing the ruler (`AnchorPicker.topAnchor`). `offset` is the row top minus the ruler.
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

  var changesLayout: Bool {
    !insertedIDs.isEmpty || !removedIDs.isEmpty || !heightChanges.isEmpty
  }
}
