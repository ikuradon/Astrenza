import SwiftUI
import TimelineSources
import TimelineSpikeKit

/// `UICollectionView` implementation of the timeline (plan 4.3, 4.5 b).
///
/// - Cells are SwiftUI (`UIHostingConfiguration` showing `TimelineRowView`).
/// - Row heights are measured up front with an offscreen sizing host and cached per row, Dynamic Type
///   size, look and width; `TimelineStackLayout` stacks the cached heights, so there is no estimate-to-actual
///   self-sizing pass that could move rows on screen.
/// - Every store batch is applied synchronously in the store's apply observer (before the frame is
///   committed): heights of changed rows are re-measured, inserts and removals are applied without
///   animation, and `contentOffset` is shifted so the anchor row keeps its offset from the ruler.
///
/// The unread pill (`TimelineUnreadPill`) overlays the top right (no layout change): its tap goes to the newest post.
/// What a pull came to (`PullLine`) lies over the top too, and "Refresh" for whoever cannot pull.
struct CollectionTimelineList: View {
  let source: any TimelineSource
  var identifier = "timeline.list"
  /// Of the tab whose first screen it is.
  var taps: TabTaps?
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.rowLook) private var look
  @Environment(\.timelineRowActivation) private var activation
  @Environment(\.timelineOpenAuthor) private var openAuthor
  @Environment(\.timelineOpenMedia) private var openMedia
  @Environment(\.timelineOpenNote) private var openNote
  @Environment(\.timelineOpenHashtag) private var openHashtag
  @Environment(\.accountWriter) private var writer
  @State private var scrollDirection = TimelineScrollDirection()
  @State private var overlayTarget = TimelineOverlayTarget()

  var body: some View {
    let unread = AppPreferences.shared.isZen ? 0 : source.unreadCount
    CollectionTimelineRepresentable(
      source: source, dynamicTypeSize: dynamicTypeSize, look: look, activation: activation, openAuthor: openAuthor,
      openMedia: openMedia, openNote: openNote, openHashtag: openHashtag, writer: writer,
      scrollDirection: scrollDirection, overlayTarget: overlayTarget, taps: taps
    )
    .accessibilityIdentifier(identifier)
    .overlay(alignment: .topTrailing) {
      TimelineUnreadPill(unread: unread, hidden: scrollDirection.isScrollingDown) {
        overlayTarget.list?.unreadPillTapped()
      }
    }
    .overlay(alignment: .top) { RefreshElement { overlayTarget.list?.pull?.run() } }
    .saysWhatPullsBrought(source.pulls, belowPill: unread > 0)
  }
}

private struct CollectionTimelineRepresentable: UIViewControllerRepresentable {
  let source: any TimelineSource
  let dynamicTypeSize: DynamicTypeSize
  let look: RowLook
  let activation: TimelineRowActivation
  let openAuthor: TimelineOpenAuthor
  let openMedia: TimelineOpenMedia
  let openNote: TimelineOpenNote
  let openHashtag: TimelineOpenHashtag
  let writer: AccountWriter?
  let scrollDirection: TimelineScrollDirection
  let overlayTarget: TimelineOverlayTarget
  let taps: TabTaps?

  func makeUIViewController(context: Context) -> CollectionTimelineController {
    let controller = CollectionTimelineController(
      source: source, dynamicTypeSize: dynamicTypeSize, look: look, activation: activation,
      mutant: CollectionTimelineMutant.fromLaunchArguments())
    controller.scrollDirection = scrollDirection
    overlayTarget.list = controller
    taps?.list = controller
    controller.openAuthor = openAuthor
    controller.openMedia = openMedia
    controller.openNote = openNote
    controller.openHashtag = openHashtag
    controller.writer = writer
    controller.pictureRoute = context.environment.pictureRoute
    controller.barFold = context.environment.barFold
    return controller
  }

  func updateUIViewController(_ controller: CollectionTimelineController, context: Context) {
    controller.update(dynamicTypeSize: dynamicTypeSize, look: look, activation: activation)
    controller.openAuthor = openAuthor
    controller.openMedia = openMedia
    controller.openNote = openNote
    controller.openHashtag = openHashtag
    controller.writer = writer
    controller.pictureRoute = context.environment.pictureRoute
    controller.barFold = context.environment.barFold
  }

  static func dismantleUIViewController(_ controller: CollectionTimelineController, coordinator: ()) {
    controller.listDismantled()
  }
}

/// The SwiftUI content of one cell, and of the sizing host that measures it.
struct CollectionRowContent: View {
  let row: TimelineRowModel
  let dynamicTypeSize: DynamicTypeSize
  var look = RowLook()
  let activation: TimelineRowActivation
  var gapAction = TimelineGapAction.none
  var actions = TimelineRowActions.none
  var writer: AccountWriter?
  var firstPosts: RelayWait?

  var body: some View {
    TimelineRowView(row: row)
      // The separator draws over the row's bottom edge and does not change its height.
      .overlay(alignment: .bottom) { if row.content.endsWithLine { Divider() } }
      .environment(\.dynamicTypeSize, dynamicTypeSize)
      .environment(\.rowLook, look)
      .environment(\.timelineRowActivation, activation)
      .environment(\.timelineGapAction, gapAction)
      .environment(\.timelineRowActions, actions)
      .environment(\.accountWriter, writer)
      .environment(\.firstPosts, firstPosts)
  }
}

/// Probe sensitivity mutants, selected with `-TimelineCollectionMutant <case name>` (`late`, `partial`, ...).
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
  /// Rule R11 ignored: the list reports every late insert or removal as off screen, so one on screen applies at
  /// once (compensated against the anchor) and moves visible posts without a user action.
  case r11Ignored
  /// When a batch removes the anchored row, the next surviving row below keeps its own position (the rule before
  /// decision 0002 "Removed anchor") instead of taking the removed row's place.
  case survivorStays
  /// A gap load keeps the gap row in place when it is the anchor (the usual rule) instead of the row above it: the post
  /// partly shown above the gap moves up by what the load inserts.
  case gapRowHeld
  /// An older-end load whose filled row is the anchor keeps the row above it in place, as a newer-end load does,
  /// instead of the row's lower neighbour: the post being read below the row moves down by what the load inserts.
  case olderEndKeepsAbove
  /// A load row's tap takes its end from the row's top edge instead of its midpoint (`LoadEnd.at(row:viewport:)`): a
  /// row whose top is in the upper half and whose midpoint is not loads the older end.
  case endByEntryEdge
  /// Never compensates a store batch that declares a row's height change to be measured (a resolve that changed the
  /// row's layout, a profile's bio): the post being read moves by every such growth above it. Other batches are
  /// compensated.
  case growthUncompensated
  /// The layout reports a height change against `collectionView.contentSize` again (the defect before): right after a
  /// structural batch that still reads the old height, so the change is counted twice and UIKit clamps the offset.
  case staleContentSize
  /// The pull ends as soon as the source's refresh ended, while the rows it brought still wait for the next
  /// tick: ended at the list's top, the rows land with the list returning to its top, and the post
  /// being read moves down by them.
  case refreshEndsBeforeRows
  /// Nothing is held while the band of a refresh ended at the list's top closes: a top insert applied then is
  /// compensated, and the animation back to the top takes the offset on over it, moving the post being read.
  case bandClosingNotHeld
  /// The closing band ends as soon as the offset reaches the list's top, without waiting for the end UIKit reports for
  /// its own return: the offset can reach the top a frame before the return's last frame, which sets it again over a
  /// compensation made in between.
  case bandReturnFromOffset
  /// A refresh that ends while the list still bounces after the pull's lift waits for the end of a scroll animation
  /// that UIKit does not run (the bounce carries the list to its top and ends as a deceleration): the hold stays on
  /// past the bounce's end, until the latch's bound.
  case closingIgnoresBounceEnd
  /// The closing hold is decided from the top that includes the band, before the refresh ends: one that ends with the
  /// list scrolled partway into its band arms no hold, and what arrives while the list goes over the rest of the band
  /// back to the content's top applies meanwhile, undone by the return's next frame.
  case partialBandNotHeld
  /// A change near the end of the list gets no end space: UIKit clamps the offset into the shorter content, and the
  /// post being read moves down by what the content lacks.
  case endShrinkClamped
  /// The end space is trimmed in every frame of a deceleration, so each of them changes UIKit's content size, instead
  /// of once when the momentum ends or a touch begins.
  case endSpaceTrimWhileDecelerating
  /// When a batch removes the anchored row and every row below it, the survivor above takes the removed row's top even
  /// when it then ends above the ruler: no post is left on screen.
  case survivorAboveScreen
  /// When a batch removes the anchored row and every post below it, the rows left below (a closing gap row, a
  /// profile's end row) stay at the removed row's top: at or above the ruler no row is left on screen, and a little
  /// below it only those rows are.
  case closingRowAboveScreen
  /// When a batch removes the anchored row, whose top is at or above the ruler, and every post below it, the rows left
  /// below take the removed row's top whenever they reach below the ruler there, and with no row left below a gap row
  /// above takes it: a sliver of a row that is no post stays on screen, and the post above it is off screen.
  case closingRowInBand
  /// When a batch removes the anchored row, posts are left below it and none of them reaches below the ruler at its
  /// top while the rows below them do, the first row left stays at the removed row's top: only rows that are no post
  /// stay on screen.
  case postBelowAboveScreen
  /// A change keeps its reference in place even where every post then ends at or above the ruler: a survivor that
  /// shrinks at the end of the list, in the batch that removes the rows below it or later, is left off screen above a
  /// screen of end space.
  case endShowsNoPost
  /// A relaunch restore places its post at the saved offset even where none of it shows (a position saved off screen),
  /// and no restore or change checks that its placement shows a post (`endShowsNoPost` too).
  case restoreOffScreen
  /// The check that a change's or a restore's placement shows a post judges the requested offset, not the one UIKit
  /// holds on the pixel grid: a post kept less than half a pixel below the ruler's end lands at it, above a screen of end
  /// space (a change of the bars' inset).
  case endCheckUnaligned
  /// Whether a row shows at an offset (a relaunch restore's post at its saved offset, a post a save stores) is judged at
  /// the requested offset, not where UIKit places it on the pixel grid: a post less than half a pixel on screen is
  /// restored or saved where it shows none of itself.
  case showsUnaligned
  /// Both checks judge the requested offset (`endCheckUnaligned` and `showsUnaligned`).
  case placementUnaligned
  /// A touch that begins after an upper-half tap on a load row leaves its tap token live: the tap's fill keeps the row's
  /// lower neighbour in place although the user touched the list in between.
  case exceptionAfterTouch
  /// A scroll after the tap (a touch and the list tracking it) leaves the token live.
  case exceptionAfterScroll
  /// An inset or offset change after the tap that is not the list's own compensation leaves the token live.
  case exceptionAfterInsetChange
  /// A newer-end tap creates a token too, and the list takes the exception for any fill of the tapped row, unlabelled:
  /// the newer end's posts push the post being read up instead of landing below the post above the row.
  case exceptionOnNewerEnd
  /// The exception is taken with the lower neighbour off screen: the kept row is one the reader does not see, and the
  /// post they read moves.
  case exceptionNeighbourOffScreen
  /// A fling (its touch, its drag and its deceleration) leaves the token live, and the exception is taken for the tapped
  /// row's fill whatever its batch's label: a fill held during the momentum applies with everything else at its end,
  /// under the exception.
  case exceptionOnHeldFill
  /// The tap's own touch, still read as tracking at the next poll, ends the token: the exception never runs after a tap
  /// that UIKit reports as tracking.
  case ownTouchClearsToken
  /// Only the upper-half exception names the row it kept with the reading position after a fill: under the usual rule a
  /// load row at the top keeps its lower neighbour, and the new reading position is read as if the reader had scrolled.
  case keptRowOnlyByException

  /// The mutant that changes the anchor compensation, if this one does.
  var compensationMutant: CollectionTimelineMutant? {
    switch self {
    case .late, .partial, .uncompensated, .growthUncompensated: self
    case .perFrameHold, .nearInvalidation, .insertsNotHeld, .wrongPick, .r11Ignored, .survivorStays, .gapRowHeld,
      .olderEndKeepsAbove, .endByEntryEdge,
      .staleContentSize, .refreshEndsBeforeRows, .bandClosingNotHeld, .bandReturnFromOffset, .closingIgnoresBounceEnd,
      .partialBandNotHeld, .endShrinkClamped, .endSpaceTrimWhileDecelerating, .survivorAboveScreen,
      .closingRowAboveScreen, .closingRowInBand, .postBelowAboveScreen, .endShowsNoPost, .restoreOffScreen,
      .endCheckUnaligned, .showsUnaligned, .placementUnaligned, .exceptionAfterTouch, .exceptionAfterScroll,
      .exceptionAfterInsetChange, .exceptionOnNewerEnd, .exceptionNeighbourOffScreen, .exceptionOnHeldFill,
      .ownTouchClearsToken, .keptRowOnlyByException:
      nil
    }
  }

  /// Debug builds only: the mutants are the probe's negative controls, so a Release app has no argument that breaks
  /// the list.
  static func fromLaunchArguments(_ defaults: UserDefaults = .standard) -> CollectionTimelineMutant? {
    #if DEBUG
      defaults.string(forKey: "TimelineCollectionMutant").flatMap(CollectionTimelineMutant.init(rawValue:))
    #else
      nil
    #endif
  }
}

/// A measurement, debug builds only (`-TimelineGrowthDuringMomentum YES`): content growth (a resolve that changes a
/// row's height) applies during a momentum, compensated, instead of waiting for its end. Top inserts, gap loads and a
/// Dynamic Type rebuild still wait. The live probe compares runs with and without it; the app always holds.
enum CollectionTimelineGrowthMeasurement {
  static func fromLaunchArguments(_ defaults: UserDefaults = .standard) -> Bool {
    #if DEBUG
      defaults.bool(forKey: "TimelineGrowthDuringMomentum")
    #else
      false
    #endif
  }
}
