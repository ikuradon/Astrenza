import Foundation
import HomeTimeline
import Observation
import TimelineRows

/// What a timeline row shows. The container reads only whether it is a post (`isPost`): it measures and draws
/// `TimelineRowView`, which renders each kind. A source maps its own data to it: the spike's synthetic generator
/// (`TimelineStore`), and the home timeline's materializer on real data (`HomeTimelineSource`).
public enum TimelineRowContent: Sendable {
  /// A range not loaded yet, loaded on demand (a fixed-height row).
  case gap
  /// A post of the spike's synthetic generator.
  case synthetic(SyntheticEvent)
  /// A post of the home timeline (a note, a note with media, or a repost), with what is stored about it now.
  case post(HomePost)
  /// A gap row of the home timeline, which loads its range when tapped (UX-3); a fixed height whatever its state.
  case homeGap(HomeGap)
  /// The home timeline's scan row: the stored posts between its two stretches no read loaded, a page of them loaded on
  /// a tap (decision 0005); a fixed height whatever its state.
  case homeScan(HomeScan)
  /// The header of a profile list (decision 0002, "Profiles"): a fixed height but for the bio the user opens.
  case profileHeader(ProfileHeaderRow)
  /// The last row of a list that loads older posts by itself: what that is doing now; a fixed height whatever it says.
  case end(TimelineEnd)
  /// A row of a post's detail.
  case thread(PostThreadRow)
}

extension TimelineRowContent {
  /// A post someone reads, not a row the list adds around the posts (a gap row, a profile's header, the end row).
  public var isPost: Bool {
    switch self {
    case .synthetic, .post: true
    case .thread(let row): row.place != nil
    case .gap, .homeGap, .homeScan, .profileHeader, .end: false
    }
  }

  /// Whether a line ends the row.
  public var endsWithLine: Bool {
    if case .thread(let row) = self { row.endsWithLine } else { true }
  }
}

/// One row of a timeline: its id, what it shows, and its resolve state. Rows are reference types so a resolve
/// updates only the row that changed; the row order (`TimelineSource.rowIDs`) changes only on inserts and
/// removals.
@MainActor @Observable
public final class TimelineRowModel: Identifiable {
  public nonisolated let id: TimelineRowID
  /// Replaced only by a resolve that keeps the row's height (`resolve(_:)`).
  public private(set) var content: TimelineRowContent
  public private(set) var state: RowResolveState
  /// The end a tap on this load row loads where the row is now, which its arrow shows. Set by the list as the row moves
  /// (`CollectionTimelineController.showLoadEnds()`), never read by a source: the tap brings its own.
  public var loadEnd = HomeLoadEnd.newer
  /// The row brings blank room below it: the last row of Home, where buttons lie over the end of the list.
  public nonisolated let hasRoomBelow: Bool
  /// The last row of a timeline with a condition: which posts it is about, in the user's language.
  public nonisolated let narrowedTo: String?

  public init(
    id: TimelineRowID, content: TimelineRowContent, state: RowResolveState = RowResolveState(),
    hasRoomBelow: Bool = false, narrowedTo: String? = nil
  ) {
    self.id = id
    self.content = content
    self.state = state
    self.hasRoomBelow = hasRoomBelow
    self.narrowedTo = narrowedTo
  }

  /// A content-only resolve of a real row (an author's profile, a repost's stored target): every part it changes has
  /// a reserved size (decision 0002, M2b-6b layout policy), so the row keeps its height.
  func resolve(_ content: TimelineRowContent) {
    self.content = content
  }

  /// Changes the state in place; assigns only when something changed, so unchanged rows do not re-render.
  public func update(_ change: (inout RowResolveState) -> Void) {
    var next = state
    change(&next)
    if next != state { state = next }
  }
}

/// What the timeline container (`CollectionTimelineController`) reads and drives, whatever produces the rows: the
/// row order and the rows, one batch per display frame (`TimelineApplyBatch`, delivered to apply observers before
/// the frame is committed), the list's momentum hold, restore requests and the reading position. The spike's
/// synthetic generator (`TimelineStore`) is one source; the materializer on real data (M2b-6b) is the next.
@MainActor
public protocol TimelineSource: AnyObject {
  /// Row ids in display order, newest first.
  var rowIDs: [TimelineRowID] { get }
  func row(_ id: TimelineRowID) -> TimelineRowModel?
  /// Timestamp of the latest batch tick (diagnostics).
  var currentTime: Double { get }
  /// The name the container's diagnostics log is written under (the synthetic source's seed, or the real timeline's
  /// name).
  var diagnosticsName: String { get }

  /// Registers a handler called synchronously inside every batch, after the rows changed and before the frame is
  /// committed; returns a token for `removeApplyObserver(_:)`.
  @discardableResult
  func addApplyObserver(_ handler: @escaping @MainActor (TimelineApplyBatch) -> Void) -> Int
  func removeApplyObserver(_ token: Int)

  /// Set by the list: its momentum hold (`TimelineGrowthHold`), asked once per tick. Weak in the source.
  var growthHold: (any TimelineGrowthHold)? { get set }

  /// Anchor to restore before the first frame (observable: the container re-arms on every change).
  var pendingRestore: TimelineAnchor? { get }
  /// The pending restore is a relaunch restore: the restored row stays put until the user acts.
  var pendingRestoreHolds: Bool { get }
  /// The restored row comes from another list, and here the rows above it may not reach up to the top of the screen: it
  /// then stands as far down as they reach.
  var pendingRestoreMayLackRows: Bool { get }
  func didRestore()
  /// The list's restored row stopped holding, or the user acted on a list whose restored row stopped holding earlier:
  /// told for every touch and every offset change the list did not make itself, with why.
  func restoredReferenceEnded(_ reason: RestoredReferenceEnd)
  /// Current reading position, reported by the list.
  var readingAnchor: TimelineAnchor? { get set }
  /// Set by the list: where it lays out a row now (`TimelineRowPlacement`). Weak in a source that keeps it; the
  /// synthetic store does not.
  var rowPlacement: (any TimelineRowPlacement)? { get set }
  /// The list applied the scroll request `id` (same UI update as its batch).
  func didApplyScroll(_ id: Int)

  /// Every unread post above the reader, shown or held, posts that just arrived included (the pill, "↑ N"). Zero for a
  /// source without a read marker (a profile, the synthetic store), whose list then shows no pill.
  var unreadCount: Int { get }
  /// The pill's tap: the newest post shows at the top (a jump, which holds no restored row), every post counts as read,
  /// and what waits under rule R11 applies.
  func jumpToNewest()
  /// Whether the list follows the newest post while the user rests at its top (Home; no other list does).
  var followsNewest: Bool { get }
  /// The list opens without a place to come back to (an account's first launch, a list that is no Home): it follows the
  /// newest post from the start, until the user moves it. One that does not follow (`followsNewest`) stops when this
  /// ends.
  var opensAtNewest: Bool { get }
  /// The user went to the top of the list, or the list followed a new post there: every post counts as read.
  func reachedNewest()
  /// The user goes to the top with one tap: the list remembers where they were, and what was unread there.
  func leftForTop()
  /// Back to that place. False: there is none.
  func goBack() -> Bool
  /// The user scrolled on from elsewhere.
  func forgetPlaceLeft()
  /// Rows that late inserts and removals waiting under rule R11 would insert or remove. The app shows no count of them;
  /// a pull to refresh reads whether any are left.
  var waitingLateCount: Int { get }
  /// The user asks to see what waits (a pull to refresh, the pill's tap): every waiting late change applies in the next
  /// batch.
  func showWaitingChanges()
  /// The user asked to see what waits (`showWaitingChanges()`), and the tick that shows it has not run yet.
  var showsWaitingRequested: Bool { get }
  /// Pull-to-refresh: shows what waits (a real source also fetches the newest page).
  func refresh()
  /// Says over the list what a pull came to; nil: nobody is asked.
  var pulls: ListPulls? { get }
  /// The user tapped the load row `id` (a gap row, the scan row, a profile's end row), whose end the list picked by
  /// where the row was (the half-screen rule): a real source loads from `end` what the row accepts
  /// (`acceptsOlderEnd(for:)`; UX-3); the synthetic one has no such tap.
  func loadGap(_ id: TimelineRowID, end: HomeLoadEnd)
  /// Whether a tap on load row `id` may load its older end, as the home list's scan row and gap rows do; a row that may
  /// not (a profile list's) loads its newer end whatever the list picked.
  func acceptsOlderEnd(for id: TimelineRowID) -> Bool
  /// A load row's tap, with the layout frames the list picked its end from and the tap token the list created for it,
  /// before `loadGap(_:end:)`: a real source tells its trace, and the older-end fill the tap starts carries the token.
  func loadRowTapped(_ tap: TimelineLoadTap)
  /// The list's tap token `token` ended (decision 0002, "Gap load, Anchoring": the upper-half exception), with why: no
  /// fill applies under it from now on.
  func tapTokenEnded(_ token: Int, reason: TapTokenEnd)
  /// The list applied the fill of tap token `token`, keeping `kept` in place: by the upper-half exception (`usual` is
  /// `nil`), or by the usual rule, with why.
  func tapTokenFillApplied(_ token: Int, kept: TimelineRowID?, usual: TapTokenUsual?)
  /// Whether unread posts would lie both above and below the reader if the list kept `kept`, the row below the posts a
  /// load row's fill brought: the upper-half exception does not run then. Asked while the list applies the fill's batch,
  /// which this source already applied.
  func unreadOnBothSides(keeping kept: TimelineRowID) -> Bool
  /// The list reports the reading position; `kept`: right after a fill whose posts landed above that row, which the list
  /// kept in place (`nil`: any other report). The posts moved, not the reader, so the report says which side of the
  /// unread range they are on. The side holds for this report only.
  func reportReadingAnchor(_ anchor: TimelineAnchor, afterFillKeeping kept: TimelineRowID?)
  /// A tap inside a row that the source handles (a real source's load buttons); the synthetic one has none.
  func perform(_ action: TimelineRowAction)
  /// A refresh is still running (a real source's fetch, until what it stored has reached the source): the planet
  /// turns until it ended, what waited when the user pulled is shown and what it brought has applied
  /// (`hasUnappliedChanges`). A change that arrives meanwhile and waits under rule R11 does not keep it turning.
  var isRefreshing: Bool { get }
  /// Changes the source received and has not applied yet: queued for its next tick, or top inserts and gap loads the
  /// list holds. Late changes waiting under rule R11 do not count. A refresh ends only once this is false, so what it
  /// brought lands while its band is open, compensated. Ended away from the list's top, it moves no row; ended at the
  /// top (nothing landed above the post being read), its band closes, and the list holds what arrives meanwhile until
  /// that return ended (`TimelineGrowthHold.holdsStructure()`).
  var hasUnappliedChanges: Bool { get }
  /// The list is touched, scrolls or was laid out anew: the source's frames come at full speed from the next one on
  /// (`FrameRest`).
  func wakeFrames()
}

/// A tap on a load row, as the list saw it: the row's layout frame and the visible area between the insets at the tap,
/// in the list's layout coordinates, the end it picked from them (`LoadEnd.at(row:viewport:)`), and the tap token it
/// created for an older end the row's source accepts (`nil` for any other tap).
public struct TimelineLoadTap: Hashable, Sendable, Codable {
  public let rowID: TimelineRowID
  public let end: HomeLoadEnd
  public let rowMinY: Double
  public let rowHeight: Double
  public let viewportMinY: Double
  public let viewportMaxY: Double
  public let token: Int?

  public init(
    rowID: TimelineRowID, end: HomeLoadEnd, rowMinY: Double, rowHeight: Double, viewportMinY: Double,
    viewportMaxY: Double, token: Int? = nil
  ) {
    self.rowID = rowID
    self.end = end
    self.rowMinY = rowMinY
    self.rowHeight = rowHeight
    self.viewportMinY = viewportMinY
    self.viewportMaxY = viewportMaxY
    self.token = token
  }

  /// The same tap with tap token `token`.
  public func with(token: Int?) -> TimelineLoadTap {
    TimelineLoadTap(
      rowID: rowID, end: end, rowMinY: rowMinY, rowHeight: rowHeight, viewportMinY: viewportMinY,
      viewportMaxY: viewportMaxY, token: token)
  }
}

/// Why the list's tap token ended (decision 0002, "Gap load, Anchoring"): every event after an upper-half tap on a load
/// row that makes its older-end fill apply under the usual anchoring instead of the upper-half exception. The list
/// holds at most one token, the last tap's, with no time limit; its own compensated offset changes (other batches, the
/// end space) end none.
public enum TapTokenEnd: String, Sendable, Codable, CaseIterable {
  /// A touch began on the list after the tap: its tracking state changed from not tracking to tracking (the tap's own
  /// touch, still read at the next tick, is no change).
  case touch
  /// The list tracked a finger: a drag began, or the offset changed while it tracked.
  case tracking
  /// The list decelerated.
  case deceleration
  /// A scripted scroll request moved the content.
  case scrollRequest
  /// The user tapped the status bar to scroll to the top.
  case scrollToTop
  /// A relaunch restore placed its row.
  case restore
  /// The user tapped the pill (at the tap: the jump places its row a tick or more later), or a restore that holds no row
  /// placed its row.
  case jump
  /// The offset or the insets changed by something other than the list's own compensation: an inset change, UIKit
  /// clamping the offset.
  case foreignOffset
  /// The list was replaced (a rebuild of its source).
  case rebuild
  /// Every height was reset (a width or Dynamic Type size change).
  case layoutReset
  /// The list left the screen (it disappeared, or the app went to the background).
  case leftScreen
  /// Another load row was tapped (the last tap's token is the only one).
  case otherTap
}

/// Why the fill of a tap token that nothing ended applied under the usual rule, not the upper-half exception (decision
/// 0002, "Gap load, Anchoring").
public enum TapTokenUsual: String, Sendable, Codable, CaseIterable {
  /// The batch applied something else with the fill.
  case otherChanges
  /// No row below the tapped one that stays shows on screen.
  case noRowBelow
  /// Unread posts would lie both above and below the reader (`TimelineSource.unreadOnBothSides(keeping:)`).
  case unreadOnBothSides
}

/// Why the list's restored row stopped holding (`TimelineSource.restoredReferenceEnded(_:)`). Only `touch` and
/// `userScroll` are the user's: the others move the list, or take the restored row away, without the user doing
/// anything.
public enum RestoredReferenceEnd: String, Sendable, CaseIterable {
  /// A finger is on the list.
  case touch
  /// The offset changed while the list tracks a finger or decelerates, or the user tapped the status bar to scroll to
  /// the top.
  case userScroll
  /// A batch removed the restored row: the row below it takes its place (the removed-anchor rule).
  case removed
  /// The offset changed with no finger, no momentum and no scroll-to-top tap: an inset change (the bars, the
  /// keyboard), or UIKit clamping the offset into shorter content.
  case offsetChanged
  /// A scripted scroll request moved the content (the probe's harness).
  case scripted

  /// The user acted on the list.
  public var isUsers: Bool { self == .touch || self == .userScroll }
}

/// Where the list lays out a row now, for a source that saves the reading position at a moment of its own (the home
/// timeline, when the reading position is a row it does not save: UX-2).
@MainActor
public protocol TimelineRowPlacement: AnyObject {
  /// The row's top minus the ruler in the list's layout now (`TimelineAnchor.offset`), or `nil` for a row the list does
  /// not show.
  func rulerOffset(of id: TimelineRowID) -> CGFloat?
  /// Whether the row, with its top `offset` from the ruler, shows more of itself in the visible area than the anchor
  /// picker's tolerance (`false` for a row the list does not show).
  func shows(_ id: TimelineRowID, atRulerOffset offset: CGFloat) -> Bool
}

extension TimelineSource {
  public var rowPlacement: (any TimelineRowPlacement)? {
    get { nil }
    set {}  // swiftlint:disable:this unused_setter_value
  }
  public var unreadCount: Int { 0 }
  public var pulls: ListPulls? { nil }
  public func restoredReferenceEnded(_ reason: RestoredReferenceEnd) {}
  public func jumpToNewest() {}
  public var followsNewest: Bool { false }
  public var opensAtNewest: Bool { false }
  public var pendingRestoreMayLackRows: Bool { false }
  public func reachedNewest() {}
  public func leftForTop() {}
  public func goBack() -> Bool { false }
  public func forgetPlaceLeft() {}
  public func loadGap(_ id: TimelineRowID, end: HomeLoadEnd) {}
  public func acceptsOlderEnd(for id: TimelineRowID) -> Bool { false }
  public func loadRowTapped(_ tap: TimelineLoadTap) {}
  public func tapTokenEnded(_ token: Int, reason: TapTokenEnd) {}
  public func tapTokenFillApplied(_ token: Int, kept: TimelineRowID?, usual: TapTokenUsual?) {}
  public func unreadOnBothSides(keeping kept: TimelineRowID) -> Bool { false }
  public func reportReadingAnchor(_ anchor: TimelineAnchor, afterFillKeeping kept: TimelineRowID?) {
    readingAnchor = anchor
  }

  /// The user tapped the load row `id`, which loads its newer end.
  public func loadGap(_ id: TimelineRowID) {
    loadGap(id, end: .newer)
  }
  public func perform(_ action: TimelineRowAction) {}
  public func wakeFrames() {}
}
