import Foundation
import HomeTimeline
import NostrKit
import Observation
import ResolverCore
import SyncCore
import TimelineRows

/// The home timeline on real data (decision 0002, M2b-6b): a `TimelineSource` over the materializer
/// (`HomeMaterializer`), fed the first page from the store and then every batch the store inserts. Changes apply
/// once per display frame, under the same rules as every source (`TimelineChangeOwner`):
/// - a post newer than every accepted post is a top insert, held during a momentum and counted as unread;
/// - a post landing between shown posts is a late insert, and a stored deletion of a shown post is a late removal,
///   both waiting under rule R11 while their position is on screen; a deletion of a post that still waits leaves it
///   out of what applies;
/// - an older post below the last row is appended at once (not held, decision 0002 "Hold"), above the end row;
/// - a profile, or a stored note a quote card shows, is a content-only resolve: it changes no height (UX-2 counts:
///   `HomeUnread`); a link card's or a media box's layout change, and a repost's target stored or deleted after it
///   showed, is a declared height change (decision 0002, "Content-sized rows").
@MainActor @Observable
public final class HomeTimelineSource: TimelineSource {
  /// The container's diagnostics name (never an account key).
  public let diagnosticsName: String
  public internal(set) var rows: [TimelineRowModel] = []
  @ObservationIgnored public let changes = TimelineChangeOwner<HomeHeldWork, HomeLateChange>()
  /// Current reading position, reported by the list; its post is saved per account (`savedPosition`, UX-2) and moves
  /// the read marker up, except while a fallback restore holds (`heldPosition`).
  public var readingAnchor: TimelineAnchor? {
    didSet {
      guard let readingAnchor else { return }
      read(readingAnchor)
    }
  }
  /// The count behind the pill (`HomeUnread`).
  @ObservationIgnored var unread = HomeUnread() { didSet { countChanged() } }
  /// The unread posts above the reader, shown or held (the pill, "↑ N").
  public private(set) var unreadCount = 0
  /// Posts by others wait above the reader, also those that came while the list was behind another tab, where it counts
  /// nothing (`lookForNew()`).
  public internal(set) var hasNew = false
  /// The pill was tapped: the next tick that holds no top insert jumps to the newest post.
  @ObservationIgnored var jumpRequested = false { didSet { rest.wake() } }
  /// The post to save for the last reading position the list reported: the post itself, or for a row that is not saved
  /// (a gap row) the post `placedPost(near:)` picked then.
  @ObservationIgnored var readPost: (id: EventID, offset: CGFloat)?
  /// Where the list lays out a row now: the offset of the post saved for a reading position that is not saved itself.
  @ObservationIgnored public weak var rowPlacement: (any TimelineRowPlacement)? {
    didSet { if rowPlacement != nil, rowPlacement !== oldValue { listCame() } }
  }
  /// A list laid out the rows already, this one or one that is gone.
  @ObservationIgnored var hadList = false
  /// Anchor to restore when its row shows (a relaunch, `restore(_:)`), cleared by `didRestore()`.
  public private(set) var pendingRestore: TimelineAnchor? { didSet { rest.wake() } }
  /// Set before the list shows, by who opens it knowing that no place was saved.
  @ObservationIgnored var opening = Opening.none
  @ObservationIgnored public private(set) var pendingRestoreHolds = false
  @ObservationIgnored public internal(set) var pendingRestoreMayLackRows = false
  /// Where the reader was when they went to the top (`goBack()`).
  @ObservationIgnored var placeLeft: PlaceLeft?
  /// The relaunch restore `pendingRestore` came from, to pick its post again (`retargetGoneRestore()`).
  @ObservationIgnored var restoreRequest: HomeRestore?
  /// The saved position a fallback restore stands in for (the saved post was not shown, so another post took its
  /// place): saved again instead of the fallback, and the reading position moves neither the saved post nor the read
  /// marker, until the user acts (`releaseHeldPosition()`).
  @ObservationIgnored public internal(set) var heldPosition: HomeSavedPosition?
  /// A pull-to-refresh fetch is running (`refreshAction`, until what it stored has reached this source).
  public internal(set) var isRefreshing = false
  /// Pull-to-refresh: asks the relays, tells the round what it hears, and returns once that is over and what they sent
  /// by then was received; the control spins until then, what waited at the pull is shown and what came has applied.
  @ObservationIgnored public var refreshAction: (@MainActor (PullRound) async -> Void)?
  public let pulls: ListPulls?
  @ObservationIgnored var pull: HomePull?
  @ObservationIgnored public weak var growthHold: (any TimelineGrowthHold)? {
    didSet {
      changes.holdChanged()
      rest.wake()
    }
  }

  @ObservationIgnored public internal(set) var materializer: HomeMaterializer { didSet { countChanged() } }
  /// Materialized updates not applied yet (applied in the next tick).
  @ObservationIgnored var pending: [HomeUpdate] = [] { didSet { if !pending.isEmpty { rest.wake() } } }
  @ObservationIgnored var modelsByID: [TimelineRowID: TimelineRowModel] = [:]
  @ObservationIgnored var indexByID: [TimelineRowID: Int] = [:]
  @ObservationIgnored private var observers: [Int: @MainActor (TimelineApplyBatch) -> Void] = [:]
  @ObservationIgnored private var nextObserverID = 0
  /// The rules that say which posts are muted (`HomeTimelineSource+Mutes.swift`).
  @ObservationIgnored public var mutes: HomeMutes
  /// What the source takes from the app that shows it: its frames, their clock, a layout constant (`HomeSourceHost`).
  @ObservationIgnored let host: HomeSourceHost
  /// Lets `host`'s frames go slow while nothing happens (`HomeTimelineSource+Frames.swift`).
  @ObservationIgnored let rest: FrameRest
  /// The posts, the read marker or the span changed since the unread posts were counted.
  @ObservationIgnored var countIsStale = true
  @ObservationIgnored public private(set) var currentTime: Double
  @ObservationIgnored var refreshTask: Task<Void, Never>?

  public static let gapRowID = TimelineRowID("gap-end")

  // Gap rows (UX-3, `HomeTimelineSource+Gaps.swift`).
  /// The sync's gaps as last reported (`showGaps(_:)`).
  @ObservationIgnored public internal(set) var reportedGaps: [ClosedRange<Int64>] = []
  /// The missing ranges of each author the sync lists as unreachable (its relays were all down): a gap row that leaves
  /// because of them says so while it waits to leave.
  @ObservationIgnored public internal(set) var unreachableGaps: [[ClosedRange<Int64>]] = []
  /// Gap loads running, by the lower bound of the gap: the range asked for.
  @ObservationIgnored public internal(set) var loadingGaps: [Int64: ClosedRange<Int64>] = [:]
  /// Why the last load of a gap failed, by its lower bound, until it is tapped again.
  @ObservationIgnored var failedGaps: [Int64: String] = [:]
  /// Gap loads that ended, with why they failed, to end in the next tick (after the posts they stored).
  @ObservationIgnored public internal(set) var finishingGapLoads: [Int64: String?] = [:] { didSet { rest.wake() } }
  /// Older-end gap loads, the rows' spans and the loads cut short (`HomeGapEnds`).
  @ObservationIgnored var gapEnds = HomeGapEnds()
  /// Gap loads that ended: when the sync no longer reports the gap, its row leaves at once.
  @ObservationIgnored var endedGapLoads: Set<Int64> = []
  /// Reported gaps that overlap the range of a load that just ended, by lower bound, and the gap row tapped: the load
  /// moved the gap's oldest end, so they take that row's place in the same batch, with its state.
  @ObservationIgnored var carriedGaps: [Int64: TimelineRowID] = [:]
  /// The generation of each gap's row (`HomeGap.rowID(lowerBound:generation:)`), by lower bound: 0 unless an
  /// older-end scan fill moved it.
  @ObservationIgnored var gapGenerations: [Int64: Int] = [:]
  /// Loads the gap row's range from the end the tap asks for (the sync's gap fill): the app's model, or a workload. It
  /// calls `gapLoadEnded` when the fill ended and what it stored reached this source.
  @ObservationIgnored public var gapLoadRequested: (@MainActor (TimelineRowID, ClosedRange<Int64>, GapEnd) -> Void)?
  // The window (decision 0005, "Restore is an anchor plus a window read around it";
  // `HomeTimelineSource+Window.swift`).
  /// The span's unread count, the scan row's load and the reads of the span's counts.
  @ObservationIgnored var span = HomeSpanState() { didSet { countChanged() } }
  /// Reads the scan row's next page (`HomeFeed.scan`): the app's model, or a workload. It calls `scanLoaded` with
  /// what it read, or `scanFailed`.
  @ObservationIgnored public var scanLoadRequested: (@MainActor (HomeScanRequest) -> Void)?
  /// Reads the span's counts again (`HomeFeed.spanCounts`) after a batch touched them: the app's model, or a workload.
  /// It calls `spanCounted` with what it read.
  @ObservationIgnored public var spanCountsRequested: (@MainActor (HomeSpanCountRequest) -> Void)?
  /// Reads the unread range's count (`HomeFeed.rangeCount`) for `rangeCounted`: the app's model, or a workload.
  @ObservationIgnored public var rangeCountRequested: (@MainActor (HomeRangeCountRequest) -> Void)?
  /// Hears every load row tap with the frames the list decided its end on and its tap token, and the time of the
  /// source's last tick: the replay's trace.
  @ObservationIgnored public var loadRowTapHeard: (@MainActor (TimelineLoadTap, Double) -> Void)?
  /// Hears every end of a tap token (`tapTokenEnded`), with the time of the source's last tick: the replay's trace.
  @ObservationIgnored public var tapTokenEndHeard: (@MainActor (Int, TapTokenEnd, Double) -> Void)?
  /// Hears every applied fill of a tap token, the row the list kept and why under the usual rule (`nil`: by the
  /// upper-half exception), with the time of the tick that applied it: the replay's trace.
  @ObservationIgnored public var tapTokenFillHeard: (@MainActor (Int, TimelineRowID?, TapTokenUsual?, Double) -> Void)?
  /// The list's tap token as this source knows it (`HomeTimelineSource+TapToken.swift`).
  @ObservationIgnored var tapTokens = HomeTapTokens()
  /// Hears the ranges of the gap rows on screen whenever they change (`tellGapsOnScreen`): the app's model, or a
  /// workload. The sync's automatic backfill leaves those rows to the user.
  @ObservationIgnored public var gapsOnScreenChanged: (@MainActor ([ClosedRange<Int64>]) -> Void)?
  /// The ranges it last heard.
  @ObservationIgnored var toldGapsOnScreen: [ClosedRange<Int64>] = []

  /// Loading older posts (`loadsOlderPosts(read:ask:)`, `HomeTimelineSource+End.swift`); `nil`: the list ends where the
  /// first page and the arrivals below it do.
  @ObservationIgnored var end: HomeEndState?
  /// A timeline with a condition (`narrows()`, `HomeTimelineSource+Narrow.swift`); `nil`: Home itself.
  @ObservationIgnored var narrow: HomeNarrowState?
  /// Whom or what a timeline with posts of its own is about (`isAbout(_:)`).
  @ObservationIgnored public internal(set) var subject: TimelineSubject?
  /// Where it opened, when it was there before (`parted(_:)`).
  @ObservationIgnored var parting = HomeGapParting()
  /// The gap rows that stand where the list jumps (`placeGapsAtJumps(now:)`).
  @ObservationIgnored var gapJumps = HomeGapJumps()

  // Resolvers (decision 0002, "Resolvers"; `HomeTimelineSource+Resolvers.swift`).
  /// Where the rows' jobs, the list's motion and mobile data mode go; none: nothing is resolved but stored profiles. A
  /// feed hears the mode first (`setMobileData`), before any window.
  @ObservationIgnored public var resolverFeed: (any HomeResolverFeed)? {
    didSet { resolverFeed?.send(.network(resolverState.network)) }
  }
  @ObservationIgnored public var resolverState = HomeResolverState()
  /// Whether a picture is ready to draw (the host's, `HomeSourceHost.pictureReady`).
  @ObservationIgnored var pictureReady: (String, ImageUse) -> Bool

  /// A deliberate break of the rules, for the workload's sensitivity runs (`HomeTimelineMutant`).
  @ObservationIgnored let mutant: HomeTimelineMutant?
  #if DEBUG
    /// Runs at the end of every tick, after its batch and the reads it asked for: the package tests' checks.
    @ObservationIgnored var tickEnded: (@MainActor () -> Void)?
  #endif
  /// Rows a late insert (R11) brought, for the checks of the simulation and the probe.
  @ObservationIgnored public internal(set) var lateInsertedIDs: Set<TimelineRowID> = []
  /// A bounded list's end row, and a profile's header (`HomeTimelineSource+Profile.swift`); `nil` for the home timeline.
  @ObservationIgnored public var profile: ProfileListState? { didSet { rest.wake() } }
  /// What the account's lists learned of pages, pictures and addresses (`HomeLinkMemory`). Set before the first page:
  /// the list starts from it, so its first measure has every card's form and aspect, and it records what it learns.
  @ObservationIgnored public var links: HomeLinkMemory? {
    didSet { if let links { start(with: links.known) } }
  }
  /// How newer posts reach the list (its definition's `updates`).
  let updates: TimelineUpdates
  /// What the screen adds: whether it counts unread posts.
  let screen: TimelineScreen
  /// The account whose list it is: a post it wrote is never unread, and one it deletes leaves at once.
  let account: PublicKey?

  /// The home timeline of `authors` (`nil`: of anybody, whatever its feed hands it): live, counting unread posts, those
  /// by `account` left out. `mutes`: the same as its feed's.
  public convenience init(
    authors: Set<PublicKey>?, account: PublicKey? = nil, diagnosticsName: String = "home",
    rowCap: Int = HomeMaterializer.defaultRowCap, mutes: MuteRules = .none, mutant: HomeTimelineMutant? = nil,
    host: HomeSourceHost
  ) {
    self.init(
      materializer: HomeMaterializer(authors: authors, rowCap: rowCap), updates: .live,
      screen: TimelineScreen(countsUnread: true), account: account, profile: nil, diagnosticsName: diagnosticsName,
      mutes: mutes, mutant: mutant, host: host)
  }

  /// A bounded list comes with its end row (in `profile`), which asks for its older pages, and only a bounded list may
  /// have a header. Why not a live list with a header: its newer posts would land between the header and the first post,
  /// a boundary between two shown rows, which the top insert rule does not handle.
  init(
    materializer: HomeMaterializer, updates: TimelineUpdates, screen: TimelineScreen, account: PublicKey?,
    profile: ProfileListState?, diagnosticsName: String, mutes: MuteRules = .none, mutant: HomeTimelineMutant?,
    host: HomeSourceHost
  ) {
    precondition((updates == .bounded) == (profile != nil), "a bounded list has the end row, a live one has none")
    self.diagnosticsName = diagnosticsName
    self.mutant = mutant
    self.materializer = materializer
    self.updates = updates
    self.screen = screen
    self.account = account
    self.profile = profile
    self.mutes = HomeMutes(rules: mutes)
    _ = self.materializer.mute(mutes.people)
    #if DEBUG
      self.materializer.boundsFollowDeletions = mutant == .boundsFollowDeletions
      self.materializer.windowMutant = mutant?.windowMutant
    #endif
    self.host = host
    rest = FrameRest(host.frames)
    pictureReady = host.pictureReady
    pulls = ListPulls(host.pulls)
    currentTime = host.clock()
    followWarnings()
  }

  // MARK: Feed

  /// The first page from the store (`HomeStoreReads.firstPage`): its posts, and apart from them the stored deletions,
  /// profiles and the quoted and reposted notes they need (never shown as posts). `cut`: the page reached its limit.
  /// `muted`: the verdict on all of them. Its rows apply in the next tick, appended to the empty list.
  public func start(_ events: [Event], context: [Event] = [], cut: Bool, muted: HomeMuteVerdict? = nil) {
    var update = HomeUpdate()
    update.appended = materializer.start(events, context: context, cut: cut, muted: ruling(muted)).compactMap {
      if case .post(let id) = $0 { return id }
      return nil
    }
    update.appendsGap = materializer.closed
    pending.append(update)
    unread.started(newest: materializer.order.first)
    startEnd(at: events.first?.createdAt)
    check(muted)
  }

  /// Events the store inserted (the sync's `storedEvents()`), and apart from them the context read for them
  /// (`HomeStoreReads.context`); they apply in the next tick. `muted`: the verdict on all of them; `nil`: nothing here
  /// can be muted.
  public func receive(_ events: [Event], context: [Event] = [], muted: HomeMuteVerdict? = nil) {
    if hasHeader { ingestHeader(context + events) }
    let update = materializer.ingest(events, context: context, muted: ruling(muted))
    // A batch that touched the span changes no row, but the span's counts are read again.
    if update.spanTouched { spanTouched() }
    if touchesRange(events) { unread.rangeTouched() }
    if !update.isEmpty { pending.append(update) }
    check(muted)
    lookForNew()
  }

  // MARK: Lookup

  public var rowIDs: [TimelineRowID] { rows.map(\.id) }

  public func row(_ id: TimelineRowID) -> TimelineRowModel? { modelsByID[id] }

  public func index(of id: TimelineRowID) -> Int? { indexByID[id] }

  /// The post a row shows (`nil` for the gap row).
  public func post(_ id: TimelineRowID) -> HomePost? {
    EventID(hex: id.rawValue).flatMap { materializer.post($0) }
  }

  public nonisolated static func rowID(_ id: EventID) -> TimelineRowID { TimelineRowID(id.hex) }

  // MARK: Apply observers

  @discardableResult
  public func addApplyObserver(_ handler: @escaping @MainActor (TimelineApplyBatch) -> Void) -> Int {
    nextObserverID += 1
    observers[nextObserverID] = handler
    return nextObserverID
  }

  public func removeApplyObserver(_ token: Int) {
    observers[token] = nil
  }

  // MARK: Restore and counts (UX-2; restore, the saved position and the jump: `HomeTimelineSource+Reading.swift`)

  /// `holdsPosition`: a relaunch restore, whose row stays put until the user acts; false for a jump.
  public func requestRestore(_ anchor: TimelineAnchor, holdsPosition: Bool) {
    (pendingRestoreHolds, pendingRestoreMayLackRows) = (holdsPosition, false)
    pendingRestore = anchor
    restoreRequest = nil
  }

  public func didRestore() {
    pendingRestore = nil
    restoreRequest = nil
  }
  public func didApplyScroll(_ id: Int) {}

  /// Counts again (`HomeUnread.recount`) and publishes the count, with the span's and the unread range's; not the
  /// account's own posts, nor muted ones. A screen that counts no unread posts counts nothing.
  func recount() {
    guard screen.countsUnread else { return }
    unread.recount(
      rows.lazy.map { row in
        self.order(row.id).flatMap { self.wroteRow(row.id) || self.materializer.leaves($0.id) ? nil : $0 }
      })
    let count = unread.unreadCount + spanUnreadCount + unread.rangeCountAbove
    if unreadCount != count { unreadCount = count }
    countIsStale = false
    lookForNew()
  }

  // MARK: Tick

  /// Applies what the materializer produced since the last tick, as one batch: resolves (one that changes its row's
  /// height declared, and held during a momentum), then top inserts and gap loads (released by the hold or not held),
  /// then the late changes R11 releases, then gap rows, then appends below the last row.
  public func tick(now: Double) {
    var isIdle = false
    defer { endTick(isIdle: isIdle) }
    currentTime = now
    beginTick()
    joinGaps()
    placeGapsAtJumps(now: now)
    var work = HomeTickWork()
    takeReleased(&work, now: now)
    var fresh = HomeHeldWork(ids: [])
    // The live tap token's fill that waited for a tick of its own applies alone; what else arrived waits a tick.
    if let fill = takeTokenFill(work, fresh: &fresh) { return applyTokenFill(fill, now: now) }
    takePending(&work, fill: &fresh, now: now)
    holdGrowth(&work, now: now)
    queueForms(work, now: now)
    finishGapLoads(into: &fresh)
    queueFill(fresh, &work, now: now)
    queueGapRows(&work, now: now)
    retargetWaitingInserts(now: now)
    let late = takeLate(work, now: now)
    let jumps = jumpRequested && !changes.holdsStructure
    guard !work.isEmpty || !late.isEmpty || jumps || scanRowPending || endRowPending else {
      retargetGoneRestore()
      if countIsStale { recount() }
      feedResolvers(changed: nil)
      isIdle = true
      return
    }
    var builder = HomeBatchBuilder()
    applyProfile(work, &builder)
    for id in work.resolved.sorted() { resolve(id, &builder) }
    insertTopAndFill(&work, &builder)
    for (change, _) in late { applyLate(change, &builder) }
    for id in work.releasedGrowth { measureReleased(id, &builder) }
    applyGapRows(work, &builder)
    append(work.appended, gap: work.appendsGap, &builder)
    applyScanRow(work, &builder)
    insertFirstGapRows(work, &builder)
    jumpNow(jumps)
    retargetGoneRestore()
    recount()
    let batch = applyBatch(work, builder, now: now)
    notifyObservers(batch)
    resolverState.pictureResolved = []
    feedResolvers(changed: batch)
  }

  /// Hands `batch` to every apply observer, in the order they registered.
  func notifyObservers(_ batch: TimelineApplyBatch) {
    for (_, handler) in observers.sorted(by: { $0.key < $1.key }) { handler(batch) }
  }
}
