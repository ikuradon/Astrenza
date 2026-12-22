import HomeTimeline
import NostrKit
import TimelineRows

/// A deliberate break of the home timeline's rules, which the real-data workload must catch.
public enum HomeTimelineMutant: String, Sendable {
  /// A deletion removes a shown post at once, ignoring R11 and the momentum hold.
  case deletionsAtOnce
  /// A profile resolve grows its row by a name line, announced as content-only (the layout policy broken).
  case resolveGrowsRow
  /// The materializer's bounds follow deletions: a post next to a removed row that still waits on screen is a top
  /// insert or an append and moves shown rows.
  case boundsFollowDeletions
  /// A card shrinks by 40 pt when its lookup ends "not found", announced as content-only.
  case notFoundCardShrinks
  /// The read marker does not follow the reading position: the unread badge and "N new" ignore reading up.
  case unreadIgnoresReading
  /// A relaunch restores the post right below the saved one, at the saved offset.
  case restoreOffByOne
  /// A fallback restore (the saved post is not shown) is saved as the reading position before the user acts.
  case fallbackSaved
  /// A fallback restore moves the read marker before the user acts.
  case fallbackMarksRead
  /// Every end of the restored row's hold releases the saved position a fallback stands in for, also a removal, an
  /// offset change the user did not make and a scripted scroll.
  case heldClearedByAnyEnd
  /// A rebuild of a list that has not placed its fallback yet (built while Home was hidden) restores the saved position
  /// the fallback stands in for, not the placement the list will make.
  case heldRebuildIgnoresPending
  /// A rebuilt or restarted list takes the saved position a fallback stands in for but not the read marker.
  case heldMarkerDropped
  /// A reading position on a gap row saves the post an earlier report saved, at the offset it had then.
  case gapAnchorStale
  /// A reading position on a post whose deletion waits saves the post next to it at its offset now even where none of
  /// it shows there (the post above, ending above the ruler): a relaunch restores a screen with no post on it.
  case substituteOffScreen
  /// A reading position on a post the list holds (a relaunch's restored post) saves its reported offset even where none
  /// of the post shows there (it shrank after the restore): a relaunch restores it where none of it shows.
  case heldOffScreen
  /// A gap load puts the posts it brings right below the gap row instead of where their order puts them.
  case fillBelowGap
  /// A loaded picture grows its row by 40 pt, announced as content-only (a box sized from the picture: the layout
  /// policy broken).
  case pictureGrowsRow
  /// A resolve that changes its row's link card (its preview or its picture's size) does not declare the height
  /// change.
  case linkGrowthUndeclared
  /// A resolve that changes its row's layout applies while the list decelerates instead of waiting for the momentum's
  /// end.
  case linkGrowthIgnoresHold
  /// A resolve that changes its row's media box (a single picture's learned size) does not declare the height change.
  case mediaGrowthUndeclared
  /// A resolve that changes its row's media box applies while the list decelerates instead of waiting for the
  /// momentum's end.
  case mediaGrowthIgnoresHold
  /// A repost whose target arrives (drawn as a full post in place of the placeholder), or whose drawn target changes
  /// its layout, does not declare the height change.
  case repostGrowthUndeclared
  /// A resolve that changes a repost's drawn target applies while the list decelerates instead of waiting for the
  /// momentum's end.
  case repostGrowthIgnoresHold
  /// A later resolve of a post whose growth is held reaches its row during the momentum when it leaves the layout the
  /// row shows (a repost's target that arrived and was held, then deleted): the row changes what it draws mid-coast.
  case heldGrowthShowsLaterResolve
  /// A quote card whose note arrives (drawn in place of the small card), goes (deleted), or changes its layout (a quoted
  /// picture's learned size), at a row's quote or at a repost's target's, does not declare the height change.
  case quoteGrowthUndeclared
  /// A resolve that changes a quote card's layout applies while the list decelerates instead of waiting for the
  /// momentum's end.
  case quoteGrowthIgnoresHold
  /// A quote card's reveal of its note's content warning does not declare the height change.
  case quoteRevealUndeclared
  /// The resolvers are never told the list moves, and are sent windows during a drag or a momentum.
  case resolvesWhileMoving
  /// A profile header's resolve grows it by 40 pt, announced as content-only (the layout policy broken).
  case headerGrows
  /// A profile's bio opens or closes without declaring the header's height change.
  case bioUndeclared
  /// A profile's bio opens or closes while the list decelerates, instead of waiting for the momentum's end.
  case bioIgnoresHold
  /// A profile list's newer posts are top inserts (Home's rule): they apply at once between the header and the first
  /// post, moving the posts below the header on screen.
  case profileTopInserts
  /// The list tells the sync that no gap row is on screen: the automatic backfill loads the row the user looks at.
  case gapsNeverOnScreen
  /// A profile list's new gap row is a top insert: it applies at once where it lands (held during a momentum), moving
  /// the rows below it on screen.
  case profileGapTopInsert
  /// A profile list's new gap row applies at once while the list decelerates, instead of waiting for the momentum's end.
  case profileGapIgnoresHold
  /// A profile list's new gap row takes the place of the shown posts of its range: they leave as it applies.
  case profileGapReplacesPosts
  /// A profile list's end row grows by 20 pt when its state changes, announced as content-only.
  case profileEndGrows
  /// An empty profile list's first load is no fill of the end row: its later batches wait as late inserts (R11).
  case profileEmptyLoadLate
  /// A profile's shown floor follows its coverage up when the coverage shrinks.
  case profileFloorRises
  /// A profile's newest page cut short above older shown posts adds no gap row there.
  case profileNoCutGap
  /// The unread badge leaves out the span's posts newer than the read marker.
  case spanNotCounted
  /// The scan row shows the span's unread posts instead of all its stored posts.
  case rowShowsUnread
  /// No unread range: passing the scan row reads every post behind it, as one read marker does.
  case rangeIgnored
  /// A post inside the unread range moves its lower end whichever side the reader came from: reading down into the
  /// range reads every post below the reader at once.
  case rangeShrinksFromBelowOnly
  /// A list rebuilt or restarted while a fallback holds takes the marker and the unread range but not the side the
  /// reader enters the range from: after its own restore at the fallback, the user's first act inside the range moves
  /// the lower end.
  case heldEntryDropped
  /// A post landing in the span is a late insert: it gets a row next to the stretch it sorts by, and the span's count
  /// still counts it.
  case spanPostsAsLateInserts
  /// A read cursor moves only by the posts the materializer accepted (`HomeWindowMutant.cursorFollowsAccepted`).
  case cursorFollowsAccepted
  /// The posts parked while a read ran are dropped when it applies (`HomeWindowMutant.parkedDropped`).
  case parkedDropped
  /// A batch that touched the span adds to its count instead of reading it again: a post stored between a window's
  /// pages and its counts counts twice.
  case spanCountIncremental
  /// A newer-end scan fill names only the scan row as filled, not the gap rows at the top stretch's lower edge it lands
  /// above.
  case scanNewerNamesOnlyScan
  /// An older-end scan fill leaves a gap row at the top stretch's lower edge where it shows when the lower stretch now
  /// reaches the gap's oldest end: the row sorts there, among the page's posts, while it stands above the scan row.
  case scanOlderLeavesGapRow
  /// A scan fill the hold released after a momentum loses its end and the gap rows it moves: its batch names no end,
  /// so the older end's lower neighbour is not kept, and a moved gap row stays where it showed.
  case scanHeldFillLosesEnd
  /// A post newer than every accepted post is a top insert before the span is checked: below a top stretch whose
  /// posts were all deleted, a post stored in the span gets a row while the span's count counts it too
  /// (`HomeWindowMutant.topClassifiedFirst`).
  case topClassifiedFirst
  /// A change to the span leaves a count read before it outstanding: its answer still decides, so a count of 0 read
  /// before a post was stored in the span merges the stretches over that post.
  case staleSpanCount
  /// A gap row a scan fill's page makes show (its gap lay entirely in the span) is a late insert, which waits under
  /// R11 while its place is on screen, instead of landing in the fill's batch.
  case scanExposedGapsLate
  /// The scan row sorts right below the top stretch's lower edge: a newer-end page that merges the stretches, or a
  /// recount that does, leaves it sorting above the clipped gap row standing above it.
  case scanKeyAtTopEdge
  /// The same, with the scan row and the clipped gap rows keeping the keys they showed with while a scan fill waits,
  /// settled only after the tick's top inserts: a top insert in that tick lands below the scan row.
  case scanKeyPinnedAtTopEdge
  /// An older-end gap load's posts apply as they are stored, batch by batch, instead of parked and applied in one
  /// batch when the load ends: the list moves again and again while relays answer.
  case olderFillInPieces
  /// The batch that applies an older-end gap load names no end for its gap row: when that row is the one the list keeps
  /// in place, the list keeps the row above it, and the post being read below the row moves down.
  case gapOlderKeepsAbove
  /// The live tap token's fill applies with the rest of its tick (a top insert, a resolve), and the batch still carries
  /// the token: the list takes the upper-half exception for a batch that is not the fill alone.
  case exceptionInMixedBatch
  /// The live tap token's fill waits for a tick of its own, but in that tick what else arrived applies with it, and the
  /// batch still carries the token: a resolve that arrives in the fill's tick shares its batch.
  case exceptionAfterTwoTicks
  /// A profile list's gap row accepts its older end: an upper-half tap creates a tap token and its fill's batch carries
  /// the list's older end and the token, so the profile list takes the upper-half exception.
  case profileFillTakesException
  /// A rebuilt list takes over the gap loads with their tap tokens and the live token of the list it replaces: the
  /// rebuilt list's fill of a load the replaced list's tap started carries that token.
  case tokenSurvivesRebuild
  /// The reading position a fill made is read as if the reader had scrolled to it: a reader who came to the load row
  /// from the posts above it reads the whole unread range above the fill's posts at once.
  case fillReadAsAScroll
  /// The upper-half exception runs with unread posts on both sides of the reader: one end of the unread range moves over
  /// posts that were never shown.
  case exceptionWithUnreadOnBothSides
  /// The upper-half exception never runs while an unread range exists, also when the reader's page is connected to it.
  case noExceptionWithARange
  /// A tick that gives a waiting fill back to the usual path lets no other fill wait for a tick of its own: the latest
  /// tap's fill, ready in that tick, applies with the one whose token it ended.
  case givenBackWaivesEveryFill
  /// The scan row and the badge show an older-end read's counts from its answer on, while its posts wait for their tick:
  /// the badge drops by posts nobody read, and the row takes a second tap.
  case waitingScanShowsItsCounts
  /// A gap reported in the place of a fill that has not landed yet is a late insert, or takes another shown row's place at
  /// once: its row applies before the fill, or waits under R11 after it.
  case waitingFillsGapsLate
  /// The reader's place is judged by the read cursors as a scan read left them, while the scan row still hides the
  /// posts it brought: the last page leaves no edge, a newer end's page moves it down, and posts nobody saw are read.
  case readerJudgedByLoadedEdge
  /// A gap row an older-end scan fill moves comes back under its next id also when a gap that lands in the same batch
  /// takes its place: it shows beside its replacement until the next tick, where its going moves the post being read.
  case replacedGapRowComesBack

  #if DEBUG
    /// The break of the window's reads this mutant is (`HomeWindowMutant`), if any.
    var windowMutant: HomeWindowMutant? {
      switch self {
      case .cursorFollowsAccepted: .cursorFollowsAccepted
      case .parkedDropped: .parkedDropped
      case .spanPostsAsLateInserts: .spanPostsAsLateInserts
      case .topClassifiedFirst: .topClassifiedFirst
      default: nil
      }
    }
  #endif
}

/// A top insert or a gap load the list holds during a momentum: the posts it brings, shown in order when it is
/// released. Or a resolve that changes its row's height (`HomeRowLayout`): the post, whose row shows what it showed
/// until the release applies everything the post got since.
public struct HomeHeldWork: TimelineHeldWork {
  var ids: [EventID]
  /// The gap rows the gap loads whose posts these are fill (none for a top insert).
  var gaps: [TimelineRowID] = []
  /// The post of a held resolve that changes its row's height (`ids` is empty then).
  var growth: EventID?
  /// A scan read's fill: the end it loaded (its posts are `ids`, the scan row is among `gaps`).
  var scanEnd: HomeLoadEnd?
  /// The gap rows an older-end scan fill moves among its posts (also among `gaps`).
  var movedGaps: [TimelineRowID] = []
  /// The gaps, by lower bound, whose rows a scan fill's page makes show.
  var exposedGaps: [Int64] = []
  /// The gap rows among `gaps` whose loads loaded their older end (`HomeOlderGapLoad`).
  var olderGaps: [TimelineRowID] = []
  /// The tap tokens of the older-end loads whose posts these are.
  var tokens: [Int] = []

  static func growth(of id: EventID) -> HomeHeldWork { HomeHeldWork(ids: [], growth: id) }

  public var rowID: TimelineRowID { growth.map(HomeTimelineSource.rowID) ?? TimelineRowID("") }
  public var request: Int? { nil }
  public var kind: GrowthHoldItemKind { growth == nil ? .insert : .layout }
  public var count: Int? { growth == nil ? ids.count : nil }
  public var points: Double? { nil }
  public var changesStructure: Bool { growth == nil }
  public var isResolve: Bool { growth != nil }
}

/// A late change of the home timeline (rule R11): a post landing below a shown row, or the removal of a shown post a
/// stored deletion removed; a gap row (UX-3) that appears or goes away without a load of it.
public enum HomeLateChange: TimelineLateChange, Hashable {
  case insert(EventID, after: TimelineRowID?)
  case remove(TimelineRowID)
  /// A gap row (by the lower bound of its range) landing below a shown row.
  case insertGap(Int64, after: TimelineRowID?)
  case removeGap(TimelineRowID)

  public var latePosition: TimelineLatePosition? {
    switch self {
    case .insert(_, let after), .insertGap(_, let after): after.map { .below($0) } ?? .top
    case .remove(let id), .removeGap(let id): .row(id)
    }
  }

  /// Posts it brings, for "N waiting": a gap row is no post.
  public var insertedCount: Int? {
    switch self {
    case .insert: 1
    case .insertGap, .removeGap: 0
    case .remove: nil
    }
  }

  public func retargeted(below removed: TimelineRowID, to replacement: TimelineRowID?) -> HomeLateChange? {
    switch self {
    case .insert(let id, let after) where after == removed: .insert(id, after: replacement)
    case .insertGap(let lower, let after) where after == removed: .insertGap(lower, after: replacement)
    default: nil
    }
  }
}

extension HomeRowLayout {
  /// The layouts of the quote cards a row draws, its own and its repost's target's: what the quote mutants compare.
  var quotes: [HomeQuoteLayout?] {
    guard case .post(let target) = repost else { return [quote, nil] }
    return [quote, target.quote]
  }

  /// Whether a quote card goes from its cover to its note between `self` and `after`: a reveal.
  func reveals(_ after: HomeRowLayout) -> Bool {
    zip(quotes, after.quotes).contains { before, after in
      guard before == .covered, case .note = after else { return false }
      return true
    }
  }
}
