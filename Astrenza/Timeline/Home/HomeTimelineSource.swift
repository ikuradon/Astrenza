import Foundation
import HomeTimeline
import NostrKit
import Observation
import QuartzCore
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
  private(set) var rows: [TimelineRowModel] = []
  @ObservationIgnored let changes = TimelineChangeOwner<HomeHeldWork, HomeLateChange>()
  /// Current reading position, reported by the list; its post is saved per account (`savedPosition`, UX-2) and moves
  /// the read marker up.
  var readingAnchor: TimelineAnchor? {
    didSet {
      // A shown post whose deletion waits under R11 is read too, but not saved (a relaunch would not show it).
      guard let readingAnchor, let order = order(readingAnchor.rowID) else { return }
      if materializer.post(order.id) != nil { readPost = (order.id, readingAnchor.offset) }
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
  /// The last post the list reported as the reading position (a gap row is never saved as one).
  @ObservationIgnored private(set) var readPost: (id: EventID, offset: CGFloat)?
  /// Anchor to restore when its row shows (a relaunch, `restore(_:)`), cleared by `didRestore()`.
  private(set) var pendingRestore: TimelineAnchor?
  @ObservationIgnored private(set) var pendingRestoreHolds = false
  /// A pull-to-refresh fetch is running (`refreshAction`, until what it stored has reached this source).
  private(set) var isRefreshing = false
  /// Pull-to-refresh: the fetch to run (the sync's resume, until the batches it stored were received); the control
  /// spins until it returns and what waited at the pull is shown.
  @ObservationIgnored var refreshAction: (@MainActor () async -> Void)?
  @ObservationIgnored weak var growthHold: (any TimelineGrowthHold)? {
    didSet { changes.holdChanged() }
  }

  @ObservationIgnored private(set) var materializer: HomeMaterializer
  /// Materialized updates not applied yet (applied in the next tick).
  @ObservationIgnored private var pending: [HomeUpdate] = []
  @ObservationIgnored private var modelsByID: [TimelineRowID: TimelineRowModel] = [:]
  @ObservationIgnored private var indexByID: [TimelineRowID: Int] = [:]
  @ObservationIgnored private var observers: [Int: @MainActor (TimelineApplyBatch) -> Void] = [:]
  @ObservationIgnored private var nextObserverID = 0
  @ObservationIgnored private var displayLink: CADisplayLink?
  @ObservationIgnored private var displayLinkTarget: DisplayLinkTarget?
  @ObservationIgnored private(set) var currentTime: Double
  @ObservationIgnored private var refreshTask: Task<Void, Never>?

  static let gapRowID = TimelineRowID("gap-end")

  /// A deliberate break of the rules, for the workload's sensitivity runs (`HomeTimelineMutant`).
  @ObservationIgnored let mutant: HomeTimelineMutant?
  /// Rows a late insert (R11) brought, for the checks of the simulation and the probe.
  @ObservationIgnored private(set) var lateInsertedIDs: Set<TimelineRowID> = []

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
  }

  func didRestore() { pendingRestore = nil }
  func didApplyScroll(_ id: Int) {}

  /// Counts again (`HomeUnread.recount`) and publishes the counts; with nothing new, the pill's avatars go too.
  func recount() {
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
  }

  // MARK: Tick

  /// Applies what the materializer produced since the last tick, as one batch: resolves, then top inserts (released
  /// by the hold or not held), then the late changes R11 releases, then appends below the last row.
  func tick(now: Double) {
    currentTime = now
    changes.beginTick()
    var top = changes.releaseHeld(growthHold, now: now).flatMap(\.work.ids)
    var appended: [EventID] = []
    var appendsGap = false
    var resolved = Set<EventID>()
    var removedAtOnce: [HomeLateChange] = []
    for update in pending {
      // A top post a deletion removed before it showed (held, or released in this tick) is never shown: it no longer
      // counts.
      for id in update.removed { unread.leftUnshown(id) }
      top += queueTop(update.top, now: now)
      for id in update.late { changes.waitLate(.insert(id, after: rowAbove(id)), request: nil, time: now) }
      for id in update.removed {
        // A removed post with no row now never gets one (what applies skips it): its removal is done.
        guard indexByID[Self.rowID(id)] != nil else {
          materializer.removalApplied(id)
          continue
        }
        if mutant == .deletionsAtOnce {
          removedAtOnce.append(.remove(Self.rowID(id)))
        } else {
          changes.waitLate(.remove(Self.rowID(id)), request: nil, time: now)
        }
      }
      appended += update.appended
      appendsGap = appendsGap || update.appendsGap
      resolved.formUnion(update.resolved)
    }
    pending.removeAll()
    retargetWaitingInserts(now: now)
    let late =
      changes.releaseLateChanges(
        now: now, hold: growthHold, structurePending: !top.isEmpty || changes.holdsStructure
      ) { indexByID[$0] != nil } + removedAtOnce.map { ($0, nil) }
    let jumps = jumpRequested && !changes.holdsStructure
    guard !top.isEmpty || !late.isEmpty || !appended.isEmpty || appendsGap || !resolved.isEmpty || jumps else {
      recount()
      return
    }
    var builder = HomeBatchBuilder()
    for id in resolved.sorted() { resolve(id, &builder) }
    insertTop(top, &builder)
    for (change, _) in late { applyLate(change, &builder) }
    append(appended, gap: appendsGap, &builder)
    jumpNow(jumps)
    recount()
    let batch = TimelineApplyBatch(
      time: now, rowIDs: rows.map(\.id), insertedIDs: builder.inserted, removedIDs: builder.removed,
      updatedIDs: builder.updated, heightChanges: [:])
    for (_, handler) in observers.sorted(by: { $0.key < $1.key }) { handler(batch) }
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
  /// queued may sit between), so R11 judges the boundary it will apply at; one whose post was deleted ends.
  private func retargetWaitingInserts(now: Double) {
    guard !changes.waitingLate.isEmpty else { return }
    changes.reviseWaiting(ending: .dropped, time: now) { change in
      guard case .insert(let id, _) = change else { return change }
      guard materializer.post(id) != nil else { return nil }
      return .insert(id, after: rowAbove(id))
    }
  }
}

// MARK: Apply
extension HomeTimelineSource {
  /// The shown row right above where post `id` lands (`nil`: above the first row).
  private func rowAbove(_ id: EventID) -> TimelineRowID? {
    guard let order = materializer.post(id)?.order else { return nil }
    let index = landingIndex(order, from: 0)
    return index > 0 ? rows[index - 1].id : nil
  }

  /// The index where a post of `order` goes among the shown rows at or after `start`: past every newer post. The
  /// gap row is the oldest.
  private func landingIndex(_ order: HomeOrder, from start: Int) -> Int {
    var low = start
    var high = rows.count
    while low < high {
      let middle = (low + high) / 2
      if let shown = self.order(rows[middle].id), shown < order { low = middle + 1 } else { high = middle }
    }
    return low
  }

  private func order(_ id: TimelineRowID) -> HomeOrder? {
    guard case .post(let post) = modelsByID[id]?.content else { return nil }
    return post.order
  }

  private func resolve(_ id: EventID, _ builder: inout HomeBatchBuilder) {
    let rowID = Self.rowID(id)
    guard let model = modelsByID[rowID], let post = materializer.post(id) else { return }
    if mutant == .repostCardGrows, case .post(let shown) = model.content, case .repost(_, _, nil) = shown.body,
      case .repost(_, _, .some) = post.body
    {
      model.update { $0.extraHeight += 40 }
    }
    model.resolve(.post(post))
    if mutant == .resolveGrowsRow { model.update { $0.extraHeight += Double(TimelineLayoutPolicy.nameLineHeight) } }
    builder.updated.insert(rowID)
  }

  private func insertTop(_ ids: [EventID], _ builder: inout HomeBatchBuilder) {
    let posts = ids.compactMap { materializer.post($0) }
    guard !posts.isEmpty else { return }
    for post in posts {
      insert(post, at: landingIndex(post.order, from: 0), &builder)
      unread.leftUnshown(post.id)
    }
    let new = posts.filter { unread.arrived.contains($0.id) }
    if !new.isEmpty {
      changes.noteNewPostAuthors(new.sorted { $0.order < $1.order }.map { .publicKey($0.author) })
    }
  }

  /// Jump to newest (when `jumps`): the newest post at the top of the list, in this tick's batch, and every post read.
  private func jumpNow(_ jumps: Bool) {
    guard jumps else { return }
    jumpRequested = false
    guard let first = rows.first(where: { order($0.id) != nil }), let newest = order(first.id) else { return }
    unread.setMarker(newest)
    requestRestore(TimelineAnchor(rowID: first.id, offset: 0), holdsPosition: false)
  }

  private func applyLate(_ change: HomeLateChange, _ builder: inout HomeBatchBuilder) {
    switch change {
    case .insert(let id, let after):
      guard let post = materializer.post(id) else { return }
      let target = changes.resolvedLateTarget(after)
      guard let start = target.map({ indexByID[$0].map { $0 + 1 } }) ?? 0 else {
        _ = changes.lateDropped(nil, time: currentTime)
        return
      }
      insert(post, at: landingIndex(post.order, from: start), &builder)
      lateInsertedIDs.insert(Self.rowID(id))
    case .remove(let rowID):
      guard let index = indexByID[rowID] else { return }
      changes.retargetLateInserts(below: rowID, to: index > 0 ? rows[index - 1].id : nil)
      rows.remove(at: index)
      modelsByID[rowID] = nil
      builder.removed.append(rowID)
      rebuildIndex()
      if let id = EventID(hex: rowID.rawValue) { materializer.removalApplied(id) }
    }
  }

  private func append(_ ids: [EventID], gap: Bool, _ builder: inout HomeBatchBuilder) {
    for post in ids.compactMap({ materializer.post($0) }) {
      insert(post, at: landingIndex(post.order, from: 0), &builder)
    }
    if gap, modelsByID[Self.gapRowID] == nil {
      let model = TimelineRowModel(id: Self.gapRowID, content: .gap)
      rows.append(model)
      modelsByID[model.id] = model
      builder.inserted.append(model.id)
      rebuildIndex()
    }
  }

  private func insert(_ post: HomePost, at index: Int, _ builder: inout HomeBatchBuilder) {
    let model = TimelineRowModel(id: Self.rowID(post.id), content: .post(post))
    guard modelsByID[model.id] == nil else { return }
    rows.insert(model, at: index)
    modelsByID[model.id] = model
    builder.inserted.append(model.id)
    rebuildIndex()
  }

  private func rebuildIndex() {
    indexByID.removeAll(keepingCapacity: true)
    for (index, model) in rows.enumerated() { indexByID[model.id] = index }
  }
}

private struct HomeBatchBuilder {
  var inserted: [TimelineRowID] = []
  var removed: [TimelineRowID] = []
  var updated: Set<TimelineRowID> = []
}
