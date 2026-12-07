import SwiftUI
import TimelineSpikeKit

/// `UICollectionView` implementation of the timeline (plan 4.3, 4.5 b).
///
/// - Cells are SwiftUI (`UIHostingConfiguration` showing `TimelineRowView`).
/// - Row heights are measured up front with an offscreen sizing host and cached per row, Dynamic Type
///   size and width; `TimelineStackLayout` stacks the cached heights, so there is no estimate-to-actual
///   self-sizing pass that could move rows on screen.
/// - Every store batch is applied synchronously in the store's apply observer (before the frame is
///   committed): heights of changed rows are re-measured, inserts and removals are applied without
///   animation, and `contentOffset` is shifted so the anchor row keeps its offset from the ruler.
struct CollectionTimelineList: View {
  let store: TimelineStore
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.timelineRowActivation) private var activation

  var body: some View {
    CollectionTimelineRepresentable(store: store, dynamicTypeSize: dynamicTypeSize, activation: activation)
      .accessibilityIdentifier("timeline.list")
  }
}

private struct CollectionTimelineRepresentable: UIViewControllerRepresentable {
  let store: TimelineStore
  let dynamicTypeSize: DynamicTypeSize
  let activation: TimelineRowActivation

  func makeUIViewController(context: Context) -> CollectionTimelineController {
    CollectionTimelineController(
      source: store, dynamicTypeSize: dynamicTypeSize, activation: activation,
      mutant: CollectionTimelineMutant.fromLaunchArguments())
  }

  func updateUIViewController(_ controller: CollectionTimelineController, context: Context) {
    controller.update(dynamicTypeSize: dynamicTypeSize, activation: activation)
  }
}

/// The SwiftUI content of one cell, and of the sizing host that measures it.
struct CollectionRowContent: View {
  let row: TimelineRowModel
  let dynamicTypeSize: DynamicTypeSize
  let activation: TimelineRowActivation

  var body: some View {
    TimelineRowView(row: row)
      // The separator draws over the row's bottom edge and does not change its height.
      .overlay(alignment: .bottom) { Divider() }
      .environment(\.dynamicTypeSize, dynamicTypeSize)
      .environment(\.timelineRowActivation, activation)
  }
}

/// Probe sensitivity mutants, selected with
/// `-TimelineCollectionMutant late|partial|uncompensated|perFrameHold|nearInvalidation|insertsNotHeld|wrongPick`.
/// Without the argument the implementation is unchanged.
enum CollectionTimelineMutant: String, Sendable {
  /// Applies every compensation one run-loop turn late (a one-frame transient).
  case late
  /// Compensates only 90 % of every height delta.
  case partial
  /// Never compensates a store batch or a Dynamic Type change: content below a change moves with it, as in
  /// a list without anchoring (the naive list's behaviour inside this container).
  case uncompensated
  /// The momentum hold decides per frame again (no latch): held growth is released, mid-deceleration, as
  /// soon as its row leaves the hold band, in the controller and in the store.
  case perFrameHold
  /// A height change invalidates only the items near the viewport again, so UIKit keeps stale attributes for
  /// items it laid out earlier and draws them off their layout frame when they scroll back into view.
  case nearInvalidation
  /// Top inserts and gap loads are not held while the list decelerates: they apply, compensated,
  /// mid-deceleration (the rule before decision 0002).
  case insertsNotHeld
  /// The container's top anchor pick (`currentReference()`) returns the row two below rule R6's: changes are
  /// compensated against the wrong row, so the R6 anchor moves by every change between the two.
  case wrongPick

  /// The mutant that changes the anchor compensation, if this one does.
  var compensationMutant: CollectionTimelineMutant? {
    switch self {
    case .late, .partial, .uncompensated: self
    case .perFrameHold, .nearInvalidation, .insertsNotHeld, .wrongPick: nil
    }
  }

  static func fromLaunchArguments(_ defaults: UserDefaults = .standard) -> CollectionTimelineMutant? {
    defaults.string(forKey: "TimelineCollectionMutant").flatMap(CollectionTimelineMutant.init(rawValue:))
  }
}
