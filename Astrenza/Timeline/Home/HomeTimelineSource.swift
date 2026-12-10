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
/// - a profile or a repost's stored target is a content-only resolve: it changes no height.
@MainActor @Observable
final class HomeTimelineSource: TimelineSource {
  /// The container's diagnostics name (never an account key).
  let diagnosticsName: String
  private(set) var rows: [TimelineRowModel] = []
  @ObservationIgnored let changes = TimelineChangeOwner<HomeHeldWork, HomeLateChange>()
  /// Current reading position, reported by the list (not persisted: no resume position yet, UX-2).
  var readingAnchor: TimelineAnchor?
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
  /// Top posts counted in "N new" and not shown yet: a deletion of one before it shows takes it out of the count.
  @ObservationIgnored private var countedUnshown: Set<EventID> = []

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

  static func rowID(_ id: EventID) -> TimelineRowID { TimelineRowID(id.hex) }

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

  // MARK: Restore (no resume position yet, UX-2)

  var pendingRestore: TimelineAnchor? { nil }
  var pendingRestoreHolds: Bool { false }
  func didRestore() {}
  func didApplyScroll(_ id: Int) {}

  // MARK: New posts, R11 and refresh

  var newPostsCount: Int { changes.newPostsCount }
  var newPostAuthors: [TimelineAuthorIdentity] { changes.newPostAuthors }
  var waitingLateCount: Int { changes.waitingLateCount }
  func acknowledgeNewPosts() {
    countedUnshown.removeAll()
    changes.acknowledgeNewPosts()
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
      // A counted top post a deletion removed before it showed (held, or released in this tick) is never shown: it no
      // longer counts as new.
      changes.uncountNewPosts(update.removed.filter { countedUnshown.remove($0) != nil }.count)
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
    guard !top.isEmpty || !late.isEmpty || !appended.isEmpty || appendsGap || !resolved.isEmpty else { return }
    var builder = HomeBatchBuilder()
    for id in resolved.sorted() { resolve(id, &builder) }
    insertTop(top, &builder)
    for (change, _) in late { applyLate(change, &builder) }
    append(appended, gap: appendsGap, &builder)
    let batch = TimelineApplyBatch(
      time: now, rowIDs: rows.map(\.id), insertedIDs: builder.inserted, removedIDs: builder.removed,
      updatedIDs: builder.updated, heightChanges: [:])
    for (_, handler) in observers.sorted(by: { $0.key < $1.key }) { handler(batch) }
  }

  /// Counts new top posts in "N new"; returns them when they apply now, or holds them during a momentum. A post a
  /// deletion already removed (both arrived since the last tick) is never shown and not counted.
  private func queueTop(_ ids: [EventID], now: Double) -> [EventID] {
    guard !ids.isEmpty else { return [] }
    let shown = ids.filter { materializer.post($0) != nil && countedUnshown.insert($0).inserted }
    changes.countNewPosts(shown.count)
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

  // MARK: Apply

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
      countedUnshown.remove(post.id)
    }
    if newPostsCount > 0 {
      changes.noteNewPostAuthors(posts.sorted { $0.order < $1.order }.map { .publicKey($0.author) })
    }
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

/// A deliberate break of the home timeline's rules, which the real-data workload must catch.
enum HomeTimelineMutant: String, Sendable {
  /// A deletion removes a shown post at once, ignoring R11 and the momentum hold.
  case deletionsAtOnce
  /// A profile resolve grows its row by a name line, announced as content-only (the layout policy broken).
  case resolveGrowsRow
  /// The materializer's bounds follow deletions: a post next to a removed row that still waits on screen is a top
  /// insert or an append and moves shown rows.
  case boundsFollowDeletions
  /// A repost's card grows by 40 pt when its note resolves, announced as content-only (the layout policy broken).
  case repostCardGrows
}

/// A top insert the list holds during a momentum: the posts it brings, shown in order when it is released.
struct HomeHeldWork: TimelineHeldWork {
  let ids: [EventID]

  var rowID: TimelineRowID { TimelineRowID("") }
  var request: Int? { nil }
  var kind: GrowthHoldItemKind { .insert }
  var count: Int? { ids.count }
  var points: Double? { nil }
  var changesStructure: Bool { true }
  var isResolve: Bool { false }
}

/// A late change of the home timeline (rule R11): a post landing below a shown row, or the removal of a shown post a
/// stored deletion removed.
enum HomeLateChange: TimelineLateChange, Hashable {
  case insert(EventID, after: TimelineRowID?)
  case remove(TimelineRowID)

  var latePosition: TimelineLatePosition? {
    switch self {
    case .insert(_, let after): after.map { .below($0) } ?? .top
    case .remove(let id): .row(id)
    }
  }

  var insertedCount: Int? {
    if case .insert = self { return 1 }
    return nil
  }

  func retargeted(below removed: TimelineRowID, to replacement: TimelineRowID?) -> HomeLateChange? {
    guard case .insert(let id, let after) = self, after == removed else { return nil }
    return .insert(id, after: replacement)
  }
}
