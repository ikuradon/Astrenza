import Foundation
import Observation
import QuartzCore
import TimelineSpikeKit

/// Timeline state for the spike, and the spike's synthetic `TimelineSource`. Resolves and mutations are applied
/// together once per display frame in the display-link callback, producing exactly one `TimelineApplyBatch` per
/// apply.
@MainActor @Observable
final class TimelineStore: TimelineSource {
  let seed: UInt64
  let timeScale: Double
  /// Separates persisted reading positions, for example per list implementation.
  let persistenceScope: String

  /// Rows in display order, newest first.
  private(set) var rows: [TimelineRowModel]
  /// New posts inserted above the reading position and not acknowledged yet ("N new" pill).
  private(set) var newPostsCount = 0
  /// Authors of the shown new posts (the pill's avatars). Written only by `TimelineStore+NewPosts`.
  var newPostAuthors: [Int] = []
  /// Rows that late inserts and removals waiting under rule R11 would insert or remove ("N waiting"). Written only
  /// by `TimelineStore+LateChanges`.
  var waitingLateCount = 0
  /// Current reading position, reported by the list implementation.
  var readingAnchor: TimelineAnchor?
  /// Anchor to restore before the first frame (relaunch, or a setup jump). Cleared by `didRestore()`.
  private(set) var pendingRestore: TimelineAnchor?
  private(set) var pendingRestoreHolds = false  // A relaunch: the restored row stays put until the user acts.
  /// Visible region and ruler in window coordinates, measured by `TimelineListView`.
  var viewport = TimelineViewport.zero

  /// Decides whether an unclamped growth for a row may apply now (scenario growth placement).
  /// `nil` allows all growth. Held growth stays pending and is offered again every frame.
  @ObservationIgnored var growthGate: (@MainActor (TimelineRowID) -> Bool)?
  /// Set by the list implementation: its momentum hold (plan 4.5 c, `TimelineGrowthHold`). Every change that
  /// resizes a row or inserts or removes rows and that it holds (growth resolves, growth and expand mutations,
  /// top inserts and gap loads) waits in the store and applies, as one batch, in the first tick after the hold
  /// releases it. Every hold and release is logged in `holdLog`. Weak: a list that goes away leaves it `nil`, and what it held is released (`detached`).
  @ObservationIgnored weak var growthHold: (any TimelineGrowthHold)? {
    didSet { holdGeneration += 1 }
  }
  /// Counts assignments of `growthHold`; `heldGeneration` is the one the held items were held under. Items
  /// held by a list that another list replaced are released (`detached`), not left to the new list's latch.
  @ObservationIgnored var holdGeneration = 0
  @ObservationIgnored var heldGeneration = 0
  /// Hold and release events since the store was created (counts are per row and growth item). Written
  /// only by `TimelineStore+GrowthHold`.
  @ObservationIgnored var holdLog = GrowthHoldLog()
  /// Called inside the tick that releases held growth, before the batch reaches the apply observers.
  @ObservationIgnored var onHoldRelease: (@MainActor (GrowthHoldLog.Release) -> Void)?
  /// When `false`, rows never schedule resolves (static scenario).
  @ObservationIgnored var resolvesEnabled: Bool

  @ObservationIgnored private var timeline: SyntheticTimeline
  /// Scheduled resolves (read by `dueResolves(now:)` in `TimelineStore+GrowthHold`).
  @ObservationIgnored var coalescer: ResolveCoalescer<ScheduledResolve>
  @ObservationIgnored private var modelsByID: [TimelineRowID: TimelineRowModel] = [:]
  /// The synthetic event behind each row (also a gap row's).
  @ObservationIgnored private var eventsByID: [TimelineRowID: SyntheticEvent] = [:]
  @ObservationIgnored private var indexByID: [TimelineRowID: Int] = [:]
  @ObservationIgnored private var activated: Set<TimelineRowID> = []
  /// Authors muted so far: rows by them that arrive later (a top insert or gap fill, also one held while the mute
  /// applied) are dimmed when they are inserted.
  @ObservationIgnored private var mutedAuthors: Set<Int> = []
  @ObservationIgnored private var queuedMutations: [(mutation: TimelineMutation, request: Int?)] = []
  /// Late inserts and removals (R11) waiting for their position to leave the screen, in arrival order, the user's
  /// request to show them (indicator tap, pull-to-refresh), and their log (`TimelineStore+LateChanges`).
  @ObservationIgnored var waitingLate: [WaitingLateChange] = []
  @ObservationIgnored var showsWaitingRequested = false
  @ObservationIgnored var lateLog = LateChangeLog()
  /// Rows removed in this tick and where late inserts below them moved (`retargetLateInserts`).
  @ObservationIgnored var lateRetargets: [TimelineRowID: TimelineRowID?] = [:]
  /// Source of late inserts: a stream of its own (id prefix `l`), so other draws stay the same.
  @ObservationIgnored private var lateInserts: SyntheticEventFactory
  /// Changes the list holds, in the order they were held (`TimelineStore+GrowthHold`).
  @ObservationIgnored var heldGrowth: [HeldGrowth] = []
  @ObservationIgnored private var queuedScrolls: [TimelineScrollRequest] = []
  @ObservationIgnored private var nextScrollID = 0
  /// Ids of scroll requests the implementation reported as applied.
  @ObservationIgnored private(set) var appliedScrollIDs: Set<Int> = []
  /// Ids of scroll requests delivered in a batch.
  @ObservationIgnored private(set) var deliveredScrollIDs: [Int] = []
  @ObservationIgnored private var observers: [Int: @MainActor (TimelineApplyBatch) -> Void] = [:]
  @ObservationIgnored private var nextObserverID = 0
  @ObservationIgnored private var displayLink: CADisplayLink?
  @ObservationIgnored private var displayLinkTarget: DisplayLinkTarget?
  /// Timestamp of the latest tick; resolves are scheduled relative to it.
  @ObservationIgnored private(set) var currentTime: Double

  init(
    seed: UInt64, eventCount: Int = SyntheticTimeline.defaultEventCount, timeScale: Double = 1,
    coalescing: CoalescingMode = .everyTick, resolvesEnabled: Bool = true, persistenceScope: String = "default"
  ) {
    self.seed = seed
    self.timeScale = timeScale
    self.persistenceScope = persistenceScope
    self.resolvesEnabled = resolvesEnabled
    self.timeline = SyntheticTimeline(seed: seed, count: eventCount)
    self.coalescer = ResolveCoalescer(mode: coalescing)
    self.lateInserts = SyntheticEventFactory(seed: seed, idPrefix: "l", authors: timeline.authors)
    self.currentTime = CACurrentMediaTime()
    self.rows = []
    self.rows = makeModels(timeline.events)
    rebuildIndex()
  }

  // MARK: Lookup

  func row(_ id: TimelineRowID) -> TimelineRowModel? { modelsByID[id] }

  /// The synthetic event a row shows.
  func event(_ id: TimelineRowID) -> SyntheticEvent? { eventsByID[id] }

  var rowIDs: [TimelineRowID] { rows.map(\.id) }

  var diagnosticsID: UInt64 { seed }

  func index(of id: TimelineRowID) -> Int? { indexByID[id] }

  // MARK: Apply observers

  /// Registers a handler called synchronously inside every apply, after the rows changed and before
  /// the frame is committed. UIKit implementations apply their snapshot and compensate here.
  @discardableResult
  func addApplyObserver(_ handler: @escaping @MainActor (TimelineApplyBatch) -> Void) -> Int {
    nextObserverID += 1
    observers[nextObserverID] = handler
    return nextObserverID
  }

  func removeApplyObserver(_ token: Int) {
    observers[token] = nil
  }

  // MARK: Activation and mutations

  /// Schedules the row's resolves relative to now. Called when a row first appears and for inserted
  /// rows. Idempotent. The schedule depends only on the seed and the row id, not on activation order.
  func activate(_ id: TimelineRowID) {
    guard resolvesEnabled, !activated.contains(id), let event = eventsByID[id] else { return }
    activated.insert(id)
    var generator = SeededGenerator(seed: seed).fork(Self.stableHash(id.rawValue))
    for resolve in ResolveScheduleBuilder.schedule(for: event, timeScale: timeScale, using: &generator) {
      coalescer.schedule(resolve, dueAt: currentTime + resolve.delay)
    }
  }

  /// Queues `mutation` tagged with the caller's `request` id, reported in the batch that applies it
  /// (`TimelineApplyBatch.requestIDs`).
  func enqueue(_ mutation: TimelineMutation, request: Int?) {
    queuedMutations.append((mutation, request))
  }

  /// Queues a scroll of `delta` points (positive = content moves up), delivered with the next batch.
  /// Returns the request id.
  ///
  /// Scripted-scroll contract, the same for every implementation and judged by the anchor probe:
  /// 1. Each request arrives in the next apply batch (`TimelineApplyBatch.scrollRequests`), together
  ///    with that batch's height changes.
  /// 2. The implementation applies the batch's layout changes and its scrolls in the same UI update,
  ///    keeping the held anchor compensated for the changes, and reports every id with
  ///    `didApplyScroll(_:)` in that update. A request not reported as applied fails the phase.
  /// 3. Over the phase, the held content must move by exactly the requested deltas, within 1 pt on
  ///    every presented frame. Positions come from presentation geometry clipped to the list's scroll
  ///    view: a row outside the clip is not on screen.
  /// 4. One handoff rule for the probe and the evaluator (`AnchorHandoff`): the held anchor is handed
  ///    over only after it was observed entirely outside the viewport by more than 2 pt, or not on
  ///    screen; the next sample pins the top anchor among the rows visible in it (overlap above
  ///    `ProbeViewport.visibilityTolerance`). The handoff frame is judged through a bridge row seen once
  ///    in both samples at the same store-order distance with no changed row in between; without one
  ///    the phase is inconclusive.
  @discardableResult
  func requestScroll(by delta: CGFloat) -> Int {
    nextScrollID += 1
    queuedScrolls.append(TimelineScrollRequest(id: nextScrollID, delta: delta))
    return nextScrollID
  }

  /// The implementation applied the scroll request `id` (same UI update as its batch).
  func didApplyScroll(_ id: Int) {
    appliedScrollIDs.insert(id)
  }

  func acknowledgeNewPosts() {
    newPostsCount = 0
    newPostAuthors = []
  }

  /// `holdsPosition`: a relaunch restore (the saved row stays put until the user acts); false for a jump.
  func requestRestore(_ anchor: TimelineAnchor, holdsPosition: Bool) {
    (pendingRestore, pendingRestoreHolds) = (anchor, holdsPosition)
  }

  func didRestore() { pendingRestore = nil }

  var pendingResolveCount: Int { coalescer.pendingCount + heldGrowth.filter(\.isResolve).count }

  // MARK: Display link

  /// Starts applying batches once per display frame.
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
  }

  /// Applies every due resolve and every queued mutation as one batch. Called once per frame by the
  /// display link; tests call it directly.
  ///
  /// Momentum hold (plan 4.5 c): the list is asked once per tick whether its momentum ended
  /// (`TimelineGrowthHold.pollMomentum()`); if so, everything it held applies in this batch. Growth the
  /// harness gate lets through (`growthGate`), and every other change that resizes a row (expand), that the
  /// list holds (`holds(_:)`) moves out of the resolve coalescer and the mutation queue into the held list,
  /// where it is not offered to the gate again: the gate admitted it, the list only defers it. Held top inserts
  /// and gap loads (`holdsStructure()`) apply in the release batch too, in hold order.
  func tick(now: Double) {
    currentTime = now
    lateRetargets.removeAll()
    let (releasedResolves, releasedMutations) = split(releaseHeldGrowth(growthHold, now: now))
    // Released growth was due earlier than anything offered now: it applies first, in hold order.
    let due = releasedResolves + dueResolves(now: now)
    let mutations = releasedMutations + dueMutations() + releaseLateChanges(now: now)
    let scrolls = queuedScrolls
    queuedScrolls.removeAll()
    guard !due.isEmpty || !mutations.isEmpty || !scrolls.isEmpty else { return }
    var builder = BatchBuilder()
    for resolve in due { apply(resolve.effect, to: resolve.rowID, &builder) }
    var dropped: Set<Int> = []
    for (mutation, request) in mutations {
      if mutation.latePosition != nil {
        if !applyLate(mutation, request: request, &builder), let request { dropped.insert(request) }
      } else {
        apply(mutation, &builder)
      }
    }
    var batch = TimelineApplyBatch(
      time: now, rowIDs: rows.map(\.id), insertedIDs: builder.inserted, removedIDs: builder.removed,
      updatedIDs: builder.updated, heightChanges: builder.heightChanges)
    batch.scrollRequests = scrolls
    batch.requestIDs = mutations.compactMap(\.request).filter { !dropped.contains($0) }
    deliveredScrollIDs.append(contentsOf: scrolls.map(\.id))
    for (_, handler) in observers.sorted(by: { $0.key < $1.key }) { handler(batch) }
  }

  /// Queued mutations; held ones (`isHeld(by:)`) move to the held list. "N new" (not held) counts top inserts here.
  private func dueMutations() -> [(mutation: TimelineMutation, request: Int?)] {
    var due: [(mutation: TimelineMutation, request: Int?)] = []
    for queued in queuedMutations {
      if queued.mutation.latePosition != nil {
        waitLate(queued.mutation, request: queued.request)
        continue
      }
      if case .insertAtTop(let count) = queued.mutation { newPostsCount += count }
      if let hold = growthHold, queued.mutation.isHeld(by: hold) {
        holdGrowth(.mutation(queued.mutation, request: queued.request))
      } else {
        due.append(queued)
      }
    }
    queuedMutations.removeAll()
    return due
  }

  private func apply(_ effect: ResolveEffect, to id: TimelineRowID, _ builder: inout BatchBuilder) {
    guard let model = modelsByID[id] else { return }
    model.update { $0.apply(effect) }
    builder.updated.insert(id)
    if effect.isGrowth {
      builder.addHeightChange(id, effect.expectedHeightDelta)
    }
  }

  private func apply(_ mutation: TimelineMutation, _ builder: inout BatchBuilder) {
    switch mutation {
    case .insertAtTop(let count):
      let events = timeline.topInserts.makeEvents(count: count)
      let models = makeModels(events)
      rows.insert(contentsOf: models, at: 0)
      register(models, &builder)
      if newPostsCount > 0 { noteNewPostAuthors(events.map(\.author.id)) }
    case .loadGap(let gapID, let count):
      guard let index = rows.firstIndex(where: { $0.id == gapID }) else { return }
      retargetLateInserts(below: gapID, to: index > 0 ? rows[index - 1].id : nil)
      let models = makeModels(timeline.gapFill.makeEvents(count: count))
      rows.replaceSubrange(index...index, with: models)
      modelsByID[gapID] = nil
      eventsByID[gapID] = nil
      builder.removed.append(gapID)
      register(models, &builder)
    case .expand(let id):
      guard let model = modelsByID[id] else { return }
      model.update {
        $0.isExpanded = true
        $0.isContentRevealed = true
      }
      builder.updated.insert(id)
      builder.heightChanges[id] = .some(nil)
    case .muteAuthor(let authorID):
      mutedAuthors.insert(authorID)
      for model in rows where eventsByID[model.id]?.author.id == authorID {
        model.update { $0.isDimmedByMute = true }
        builder.updated.insert(model.id)
      }
    case .growth(let id, let points):
      apply(.unclampedGrowth(points: points), to: id, &builder)
    case .insertLate, .removeLate:
      _ = applyLate(mutation, request: nil, &builder)
    }
  }

  /// A late insert below its row, or a late removal (rule R11 decided that it applies now).
  /// An insert below a row retargeted in this tick follows it (`resolvedLateTarget`). Returns false, logging
  /// the change as dropped, when its row is gone.
  private func applyLate(_ mutation: TimelineMutation, request: Int?, _ builder: inout BatchBuilder) -> Bool {
    switch mutation {
    case .insertLate(let after, let count):
      let target = resolvedLateTarget(after)
      let index = target.map { indexByID[$0].map { $0 + 1 } } ?? 0
      guard let index else { return lateDropped(request) }
      let models = makeModels(lateInserts.makeEvents(count: count))
      rows.insert(contentsOf: models, at: index)
      register(models, &builder)
    case .removeLate(let row):
      guard let index = indexByID[row] else { return lateDropped(request) }
      retargetLateInserts(below: row, to: index > 0 ? rows[index - 1].id : nil)
      rows.remove(at: index)
      (modelsByID[row], eventsByID[row]) = (nil, nil)
      builder.removed.append(row)
      rebuildIndex()
    default:
      return false
    }
    return true
  }

  /// Rows for new synthetic events (a gap event becomes a gap row); remembers each event.
  private func makeModels(_ events: [SyntheticEvent]) -> [TimelineRowModel] {
    events.map { event in
      eventsByID[event.id] = event
      return TimelineRowModel(synthetic: event)
    }
  }

  private func register(_ models: [TimelineRowModel], _ builder: inout BatchBuilder) {
    rebuildIndex()
    for model in models {
      if let author = eventsByID[model.id]?.author.id, mutedAuthors.contains(author) {
        model.update { $0.isDimmedByMute = true }
      }
      builder.inserted.append(model.id)
      activate(model.id)
    }
  }

  private func rebuildIndex() {
    modelsByID.removeAll(keepingCapacity: true)
    indexByID.removeAll(keepingCapacity: true)
    for (index, model) in rows.enumerated() {
      modelsByID[model.id] = model
      indexByID[model.id] = index
    }
  }
}

private struct BatchBuilder {
  var inserted: [TimelineRowID] = []
  var removed: [TimelineRowID] = []
  var updated: Set<TimelineRowID> = []
  var heightChanges: [TimelineRowID: Double?] = [:]

  mutating func addHeightChange(_ id: TimelineRowID, _ points: Double) {
    switch heightChanges[id] {
    case .some(.some(let existing)): heightChanges[id] = .some(existing + points)
    case .some(.none): break
    case .none: heightChanges[id] = .some(points)
    }
  }
}
