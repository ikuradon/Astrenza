import Foundation
import HomeTimeline
import NostrKit
import Observation
import QuartzCore
import ResolverCore
import TimelineSpikeKit

/// The home timeline on real data (decision 0002, M2b-6b): a `TimelineSource` over the materializer
/// (`HomeMaterializer`), fed the first page from the store and then every batch the store inserts. Changes apply
/// once per display frame, under the same rules as every source (`TimelineChangeOwner`):
/// - a post newer than every accepted post is a top insert, held during a momentum and counted in "N new";
/// - a post landing between shown posts is a late insert, and a stored deletion of a shown post is a late removal,
///   both waiting under rule R11 while their position is on screen; a deletion of a post that still waits leaves it
///   out of what applies;
/// - an older post below the last row is appended at once (not held, decision 0002 "Hold"), and so is the gap row
///   that closes the window;
/// - a profile or a repost's stored target is a content-only resolve: it changes no height (UX-2 counts: `HomeUnread`).
@MainActor @Observable
final class HomeTimelineSource: TimelineSource {
  /// The container's diagnostics name (never an account key).
  let diagnosticsName: String
  var rows: [TimelineRowModel] = []
  @ObservationIgnored let changes = TimelineChangeOwner<HomeHeldWork, HomeLateChange>()
  /// Current reading position, reported by the list; its post is saved per account (`savedPosition`, UX-2) and moves
  /// the read marker up.
  var readingAnchor: TimelineAnchor? {
    didSet {
      // A shown post whose deletion waits under R11 is read too, but not saved (a relaunch would not show it).
      guard let readingAnchor else { return }
      if let post = savablePost(readingAnchor.rowID) {
        readPost = (post, readingAnchor.offset)
      } else if mutant != .gapAnchorStale, let placed = placedPost(near: readingAnchor.rowID) {
        readPost = placed
      }
      guard let order = order(readingAnchor.rowID) else { return }
      if mutant != .unreadIgnoresReading {
        unread.read(order)
        recount()
      }
    }
  }
  /// The count behind the unread badge and "N new" (`HomeUnread`).
  @ObservationIgnored var unread = HomeUnread()
  /// Posts above the read marker, shown or held (the unread badge, "↑ N").
  private(set) var unreadCount = 0
  /// The unread posts that arrived as top posts since "N new" was last acknowledged.
  private(set) var newPostsCount = 0
  /// The unread badge was tapped: the next tick that holds no top insert jumps to the newest post.
  @ObservationIgnored var jumpRequested = false
  /// The post to save for the last reading position the list reported: the post itself, or for a row that is not saved
  /// (a gap row) the post `placedPost(near:)` picked then.
  @ObservationIgnored private(set) var readPost: (id: EventID, offset: CGFloat)?
  /// Where the list lays out a row now: the offset of the post saved for a reading position that is not saved itself.
  @ObservationIgnored weak var rowPlacement: (any TimelineRowPlacement)?
  /// Anchor to restore when its row shows (a relaunch, `restore(_:)`), cleared by `didRestore()`.
  private(set) var pendingRestore: TimelineAnchor?
  @ObservationIgnored private(set) var pendingRestoreHolds = false
  /// The relaunch restore `pendingRestore` came from, to pick its post again (`retargetGoneRestore()`).
  @ObservationIgnored var restoreRequest: HomeRestore?
  /// A pull-to-refresh fetch is running (`refreshAction`, until what it stored has reached this source).
  private(set) var isRefreshing = false
  /// Pull-to-refresh: the fetch to run (the sync's resume, until the batches it stored were received); the control
  /// spins until it returns and what waited at the pull is shown.
  @ObservationIgnored var refreshAction: (@MainActor () async -> Void)?
  @ObservationIgnored weak var growthHold: (any TimelineGrowthHold)? {
    didSet { changes.holdChanged() }
  }

  @ObservationIgnored var materializer: HomeMaterializer
  /// Materialized updates not applied yet (applied in the next tick).
  @ObservationIgnored var pending: [HomeUpdate] = []
  @ObservationIgnored var modelsByID: [TimelineRowID: TimelineRowModel] = [:]
  @ObservationIgnored var indexByID: [TimelineRowID: Int] = [:]
  @ObservationIgnored private var observers: [Int: @MainActor (TimelineApplyBatch) -> Void] = [:]
  @ObservationIgnored private var nextObserverID = 0
  @ObservationIgnored private var displayLink: CADisplayLink?
  @ObservationIgnored private var displayLinkTarget: DisplayLinkTarget?
  @ObservationIgnored private(set) var currentTime: Double
  @ObservationIgnored private var refreshTask: Task<Void, Never>?

  static let gapRowID = TimelineRowID("gap-end")

  // Gap rows (UX-3, `HomeTimelineSource+Gaps.swift`).
  /// The sync's gaps as last reported (`showGaps(_:)`).
  @ObservationIgnored var reportedGaps: [ClosedRange<Int64>] = []
  /// Gap loads running, by the lower bound of the gap: the range asked for.
  @ObservationIgnored var loadingGaps: [Int64: ClosedRange<Int64>] = [:]
  /// Why the last load of a gap failed, by its lower bound, until it is tapped again.
  @ObservationIgnored var failedGaps: [Int64: String] = [:]
  /// Gap loads that ended, with why they failed, to end in the next tick (after the posts they stored).
  @ObservationIgnored var finishingGapLoads: [Int64: String?] = [:]
  /// Gap loads that ended: when the sync no longer reports the gap, its row leaves at once.
  @ObservationIgnored var endedGapLoads: Set<Int64> = []
  /// Reported gaps that overlap the range of a load that just ended, by lower bound, and the gap row tapped: the load
  /// moved the gap's oldest end, so they take that row's place in the same batch, with its state.
  @ObservationIgnored var carriedGaps: [Int64: TimelineRowID] = [:]
  /// Loads the gap row's range (the sync's gap fill): the app's model, or a workload. It calls `gapLoadEnded` when
  /// the fill ended and what it stored reached this source.
  @ObservationIgnored var gapLoadRequested: (@MainActor (TimelineRowID, ClosedRange<Int64>) -> Void)?
  /// Hears the ranges of the gap rows on screen whenever they change (`tellGapsOnScreen`): the app's model, or a
  /// workload. The sync's automatic backfill leaves those rows to the user.
  @ObservationIgnored var gapsOnScreenChanged: (@MainActor ([ClosedRange<Int64>]) -> Void)?
  /// The ranges it last heard.
  @ObservationIgnored var toldGapsOnScreen: [ClosedRange<Int64>] = []

  // Resolvers (decision 0002, "Resolvers"; `HomeTimelineSource+Resolvers.swift`).
  /// Where the rows' jobs, the list's motion and mobile data mode go; none: nothing is resolved but stored profiles. A
  /// feed hears the mode first (`setMobileData`), before any window.
  @ObservationIgnored var resolverFeed: (any HomeResolverFeed)? {
    didSet { resolverFeed?.send(.mobileData(resolverState.mobileData)) }
  }
  @ObservationIgnored var resolverState = HomeResolverState()
  /// Whether a picture is ready to draw (the app's image cache).
  @ObservationIgnored var pictureReady: (String, ImageUse) -> Bool = { ResolverDisplay.shared.image($0, $1) != nil }

  /// A deliberate break of the rules, for the workload's sensitivity runs (`HomeTimelineMutant`).
  @ObservationIgnored let mutant: HomeTimelineMutant?
  /// Rows a late insert (R11) brought, for the checks of the simulation and the probe.
  @ObservationIgnored var lateInsertedIDs: Set<TimelineRowID> = []
  /// A profile list's header and end row (`HomeTimelineSource+Profile.swift`); `nil` for the home timeline.
  @ObservationIgnored var profile: ProfileListState?

  init(
    authors: Set<PublicKey>, diagnosticsName: String = "home", rowCap: Int = HomeMaterializer.defaultRowCap,
    mutant: HomeTimelineMutant? = nil
  ) {
    self.diagnosticsName = diagnosticsName
    self.mutant = mutant
    materializer = HomeMaterializer(authors: authors, rowCap: rowCap)
    #if DEBUG
      materializer.boundsFollowDeletions = mutant == .boundsFollowDeletions
    #endif
    currentTime = CACurrentMediaTime()
  }

  // MARK: Feed

  /// The first page from the store (`HomeStoreReads.firstPage`): its posts, and apart from them the stored deletions,
  /// profiles and repost targets they need (never shown as posts). `cut`: the page reached its limit. Its rows apply
  /// in the next tick, appended to the empty list.
  func start(_ events: [Event], context: [Event] = [], cut: Bool) {
    var update = HomeUpdate()
    update.appended = materializer.start(events, context: context, cut: cut).compactMap {
      if case .post(let id) = $0 { return id }
      return nil
    }
    update.appendsGap = materializer.closed
    pending.append(update)
    unread.started(newest: materializer.order.first)
  }

  /// Events the store inserted (the sync's `storedEvents()`), and apart from them the context read for them
  /// (`HomeStoreReads.context`); they apply in the next tick.
  func receive(_ events: [Event], context: [Event] = []) {
    if isProfile { ingestHeader(context + events) }
    let update = materializer.ingest(events, context: context)
    if !update.isEmpty { pending.append(update) }
  }

  // MARK: Lookup

  var rowIDs: [TimelineRowID] { rows.map(\.id) }

  func row(_ id: TimelineRowID) -> TimelineRowModel? { modelsByID[id] }

  func index(of id: TimelineRowID) -> Int? { indexByID[id] }

  /// The post a row shows (`nil` for the gap row).
  func post(_ id: TimelineRowID) -> HomePost? {
    EventID(hex: id.rawValue).flatMap { materializer.post($0) }
  }

  nonisolated static func rowID(_ id: EventID) -> TimelineRowID { TimelineRowID(id.hex) }

  // MARK: Apply observers

  @discardableResult
  func addApplyObserver(_ handler: @escaping @MainActor (TimelineApplyBatch) -> Void) -> Int {
    nextObserverID += 1
    observers[nextObserverID] = handler
    return nextObserverID
  }

  func removeApplyObserver(_ token: Int) {
    observers[token] = nil
  }

  // MARK: Restore and counts (UX-2; restore, the saved position and the jump: `HomeTimelineSource+Reading.swift`)

  /// `holdsPosition`: a relaunch restore, whose row stays put until the user acts; false for a jump.
  func requestRestore(_ anchor: TimelineAnchor, holdsPosition: Bool) {
    (pendingRestore, pendingRestoreHolds) = (anchor, holdsPosition)
    restoreRequest = nil
  }

  func didRestore() {
    pendingRestore = nil
    restoreRequest = nil
  }
  func didApplyScroll(_ id: Int) {}

  /// Counts again (`HomeUnread.recount`) and publishes the counts; with nothing new, the pill's avatars go too. A
  /// profile list counts nothing.
  func recount() {
    guard !isProfile else { return }
    unread.recount(rows.lazy.map { self.order($0.id) })
    if unreadCount != unread.unreadCount { unreadCount = unread.unreadCount }
    if newPostsCount != unread.newCount { newPostsCount = unread.newCount }
    if unread.newCount == 0, !changes.newPostAuthors.isEmpty { changes.acknowledgeNewPosts() }
  }

  // MARK: New posts, R11 and refresh

  var newPostAuthors: [TimelineAuthorIdentity] { changes.newPostAuthors }
  var waitingLateCount: Int { changes.waitingLateCount }
  func acknowledgeNewPosts() {
    unread.acknowledge()
    changes.acknowledgeNewPosts()
    recount()
  }
  func showWaitingChanges() { changes.showWaitingChanges() }
  var showsWaitingRequested: Bool { changes.showsWaitingRequested }

  /// Pull-to-refresh: shows what waits and runs the fetch; `isRefreshing` stays true until the fetch returns.
  func refresh() {
    showWaitingChanges()
    guard let refreshAction, !isRefreshing else { return }
    isRefreshing = true
    refreshTask = Task { [weak self] in
      await refreshAction()
      self?.isRefreshing = false
    }
  }

  // MARK: Display link

  func start() {
    guard displayLink == nil else { return }
    let target = DisplayLinkTarget { [weak self] link in self?.tick(now: link.timestamp) }
    let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.step(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    displayLink = link
    displayLinkTarget = target
  }

  func stop() {
    displayLink?.invalidate()
    displayLink = nil
    displayLinkTarget = nil
    refreshTask?.cancel()
    // A list whose frames stopped shows no row: the backfill may load what it showed.
    if !toldGapsOnScreen.isEmpty {
      toldGapsOnScreen = []
      gapsOnScreenChanged?([])
    }
  }

  // MARK: Tick

  /// Applies what the materializer produced since the last tick, as one batch: resolves, then top inserts and gap
  /// loads (released by the hold or not held), then the late changes R11 releases, then gap rows, then appends below
  /// the last row.
  func tick(now: Double) {
    // After the batch and the resolvers, whatever the tick applied.
    defer { tellGapsOnScreen() }
    currentTime = now
    changes.beginTick()
    var work = HomeTickWork()
    for item in changes.releaseHeld(growthHold, now: now) {
      if !item.work.gaps.isEmpty {
        work.fill += item.work.ids
        for gap in item.work.gaps { work.filled(gap) }
      } else {
        work.top += item.work.ids
      }
    }
    var fresh = HomeHeldWork(ids: [])
    takePending(&work, fill: &fresh, now: now)
    finishGapLoads()
    queueFill(fresh, &work, now: now)
    queueGapRows(&work, now: now)
    retargetWaitingInserts(now: now)
    let late =
      changes.releaseLateChanges(
        now: now, hold: growthHold,
        structurePending: !work.top.isEmpty || !work.fill.isEmpty || changes.holdsStructure
      ) { indexByID[$0] != nil } + work.removedAtOnce.map { ($0, nil) }
    let jumps = jumpRequested && !changes.holdsStructure
    guard !work.isEmpty || !late.isEmpty || jumps else {
      retargetGoneRestore()
      recount()
      feedResolvers(changed: nil)
      return
    }
    var builder = HomeBatchBuilder()
    applyProfile(work, &builder)
    for id in work.resolved.sorted() { resolve(id, &builder) }
    insertTop(work.top, &builder)
    insertFill(work.fill, gap: work.filledGap, &builder)
    for (change, _) in late { applyLate(change, &builder) }
    applyGapRows(work, &builder)
    append(work.appended, gap: work.appendsGap, &builder)
    insertFirstGapRows(work, &builder)
    jumpNow(jumps)
    retargetGoneRestore()
    recount()
    var batch = TimelineApplyBatch(
      time: now, rowIDs: rows.map(\.id), insertedIDs: builder.inserted, removedIDs: builder.removed,
      updatedIDs: builder.updated, heightChanges: builder.heightChanges)
    batch.filledGaps = work.filledGaps
    if isProfile, !work.appended.isEmpty { batch.filledGaps.append(Self.gapRowID) }
    for (_, handler) in observers.sorted(by: { $0.key < $1.key }) { handler(batch) }
    resolverState.pictureResolved = []
    feedResolvers(changed: batch)
  }
}

// MARK: Taking updates
extension HomeTimelineSource {
  /// The materialized updates since the last tick, and a profile list's header and end row work.
  private func takePending(_ work: inout HomeTickWork, fill: inout HomeHeldWork, now: Double) {
    for update in pending { take(update, &work, fill: &fill, now: now) }
    pending.removeAll()
    takeProfileWork(&work)
  }

  /// One materialized update into this tick's work: top posts (counted, held during a momentum), late inserts (waiting
  /// under R11, except what a gap load brings: `fill`), removals, appends and resolves.
  private func take(_ update: HomeUpdate, _ work: inout HomeTickWork, fill: inout HomeHeldWork, now: Double) {
    // A top post a deletion removed before it showed (held, or released in this tick) is never shown: it no longer
    // counts.
    for id in update.removed { unread.leftUnshown(id) }
    if isProfile, mutant != .profileTopInserts {
      // Below the header: a boundary between two shown rows.
      for id in update.top { changes.waitLate(.insert(id, after: rowAbove(id)), request: nil, time: now) }
    } else {
      work.top += queueTop(update.top, now: now)
    }
    for id in update.late {
      if let gap = loadingGap(of: id) {
        fill.ids.append(id)
        if !fill.gaps.contains(gap) { fill.gaps.append(gap) }
      } else {
        changes.waitLate(.insert(id, after: rowAbove(id)), request: nil, time: now)
      }
    }
    for id in update.removed {
      // A removed post with no row now never gets one (what applies skips it): its removal is done.
      guard indexByID[Self.rowID(id)] != nil else {
        materializer.removalApplied(id)
        continue
      }
      if mutant == .deletionsAtOnce {
        work.removedAtOnce.append(.remove(Self.rowID(id)))
      } else {
        changes.waitLate(.remove(Self.rowID(id)), request: nil, time: now)
      }
    }
    work.appended += update.appended
    work.appendsGap = work.appendsGap || update.appendsGap
    work.resolved.formUnion(update.resolved)
  }

  /// Counts new top posts (unread, and new in "N new"); returns them when they apply now, or holds them during a
  /// momentum. A post a deletion already removed (both arrived since the last tick) is never shown and not counted.
  private func queueTop(_ ids: [EventID], now: Double) -> [EventID] {
    guard !ids.isEmpty else { return [] }
    unread.arrive(ids.filter { materializer.post($0) != nil })
    if let hold = growthHold, hold.holdsStructure() {
      changes.hold(HomeHeldWork(ids: ids), time: now)
      return []
    }
    return ids
  }

  /// Every waiting late insert moves below the shown row now right above where it lands (rows shown since it was
  /// queued may sit between), so R11 judges the boundary it will apply at; one whose post was deleted ends, and so does
  /// a gap row the sync no longer reports.
  private func retargetWaitingInserts(now: Double) {
    guard !changes.waitingLate.isEmpty else { return }
    let gaps = visibleGaps()
    changes.reviseWaiting(ending: .dropped, time: now) { change in
      switch change {
      case .insert(let id, _):
        guard let order = materializer.post(id)?.order else { return nil }
        return .insert(id, after: rowAbove(order))
      case .insertGap(let lower, _):
        guard gaps[lower] != nil else { return nil }
        return .insertGap(lower, after: rowAbove(HomeGapKeys.key(lower)))
      case .removeGap(let id):
        // A gap the sync reports again stays.
        return HomeGap.lowerBound(of: id).flatMap { gaps[$0] } == nil ? change : nil
      case .remove:
        return change
      }
    }
  }
}
