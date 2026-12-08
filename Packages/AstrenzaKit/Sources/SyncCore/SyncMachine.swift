import AstrenzaCore
import NostrKit
import RelayCore

/// The home sync of one read-only account (decision 0002, "Sync, coverage and gaps", "Outbox, relays and modes"; plan
/// 5.2, 5.7), a pure machine `(state, input, now) -> (state, [command])` (R1). The shell owns the relay sessions and the
/// store: it submits and cancels the requests this machine names, writes what arrives, records shapes and intervals,
/// runs retention when told, and passes back session changes, events, ends and confirmations in arrival order.
///
/// - Plan: the outbox planner over the follows' routes, re-run when a relay turns out not to serve the account. Ties go
///   to relays open now. A relay whose status shows `degradeAfterFailures` consecutive connection failures is degraded
///   for `degradedCooldown`: left out of the plan, its authors replanned to other relays. Degraded relays and ended
///   cooldowns are replanned in one batch per `replanTick`, not one replan per relay.
/// - Per relay: one live stream with `since` = the synced upper end minus 60 s (an upper end in the future is clamped
///   to now), cancelled when the connection goes away and sent again with a new `since` when it returns, and held back
///   while ranges page there if it would take every subscription slot; and paged
///   ranges (`RangePager`), each honouring `limitsChanged` with a new pager and the observed page caps (a pager's proven
///   cap is recorded once when it stops; a larger page disproves it).
/// - Resume (S2, on every resume): each route pages its newest page down to its previous coverage; the completeness
///   confirmations belong to that page. Complete means no gap; more events mean a gap row for the rest. Resumes run at
///   most `budget.resume` relays at once, in `OutboxPlanner.burstOrder`. The reading position is not this machine's.
/// - Coverage is recorded only after EOSE and never over events that were not stored: a completed range records all of
///   it, a range out of pages or out of time (every range has a time limit) the top every piece fetched.
/// - A stopped range cancels its outstanding page requests, including those held for AUTH. A range on a relay with an
///   open AUTH question stalls for AUTH at once. A network path going down or the app going to the background stops
///   every range and is reported, instead of leaving pagers paging.
/// - Retention waits until no range is paging, and no range starts while it runs.
public struct SyncMachine: Hashable, Sendable {
  public let config: SyncConfig
  public internal(set) var account: PublicKey?
  public internal(set) var follows: [PublicKey] = []
  public internal(set) var routes: [PublicKey: AuthorRoute] = [:]
  public internal(set) var ownReadRelays: [RelayURL] = []
  public internal(set) var reservedSockets: Set<RelayURL> = []
  public internal(set) var plan = OutboxPlan()
  public internal(set) var coverage: CoverageSnapshot
  /// Relays that cannot serve this account, with the reason (listed in relay diagnostics).
  public internal(set) var cannotServe: [RelayURL: String] = [:]
  /// Relays degraded by repeated connection failures, with the end of their cooldown (relay diagnostics).
  public internal(set) var degraded: [RelayURL: Instant] = [:]
  /// A batched replan is scheduled (`SyncTimer.replan`).
  var replanScheduled = false
  public internal(set) var relays: [RelayURL: RelaySync] = [:]
  /// The latest status of every relay session the shell reported, in the plan or not.
  public internal(set) var statuses: [RelayURL: RelayStatus] = [:]
  /// Where the home timeline starts: a relay with no coverage for its authors resumes down to here (set at start,
  /// `initialWindow` before it).
  public internal(set) var windowStart: Int64 = 0
  public internal(set) var ranges: [Int: SyncRange] = [:]
  public internal(set) var pageCaps = ObservedPageCaps()
  public internal(set) var pathAvailable = true
  public internal(set) var foreground = true
  var retention = RetentionPhase.idle
  var resumeQueue: [RelayURL] = []
  var held: [RangePlan] = []
  var owners: [RequestID: RequestOwner] = [:]
  var pageEvents: [RequestID: [Event]] = [:]
  var nextRange = 0
  var nextRequest = 0
  var now = Instant.zero
  var unixNow: Int64 = 0

  public init(config: SyncConfig = SyncConfig()) {
    self.config = config
    coverage = CoverageSnapshot(kinds: config.kinds)
  }

  /// Paging may run: the path is up, the app is in the foreground and retention is not waiting or running.
  public var canPage: Bool { pathAvailable && foreground && retention == .idle }

  /// The gaps of the home timeline in the window, from the coverage this machine holds.
  public func gaps(in window: ClosedRange<Int64>) -> GapReport {
    GapReport.compute(plan: plan, routes: routes, coverage: coverage, window: window)
  }

  /// `unixTime` is the wall time (Unix seconds) at `now`: ranges end there and live streams start from it.
  public mutating func handle(_ input: SyncInput, now: Instant, unixTime: Int64) -> [SyncCommand] {
    self.now = now
    unixNow = unixTime
    var output: [SyncCommand] = []
    switch input {
    case .start(let setup): start(setup, &output)
    case .relayStatus(let relay, let status): statusChanged(relay, status, &output)
    case .events(_, let id, let events, let unstored): received(id, events, unstored: unstored, &output)
    case .finished(let relay, let id, let outcome): finished(relay, id, outcome, &output)
    case .routeCannotServe(let relay, let reason): routeCannotServe(relay, reason: reason, &output)
    case .routeUsable(let relay): routeUsable(relay, &output)
    case .timer(let timer): fired(timer, &output)
    default: app(input, &output)
    }
    return output
  }

  private mutating func fired(_ timer: SyncTimer, _ output: inout [SyncCommand]) {
    switch timer {
    case .range(let id): if ranges[id] != nil { end(id, .stopped(.timeLimit), &output) }
    case .replan: batchedReplan(&output)
    case .degraded(let relay): cooldownEnded(relay, &output)
    }
  }

  /// Inputs from the app: lifecycle, path, user actions and the store.
  private mutating func app(_ input: SyncInput, _ output: inout [SyncCommand]) {
    switch input {
    case .networkPath(let available): networkPath(available: available, &output)
    case .background: lifecycle(foreground: false, &output)
    case .foreground: lifecycle(foreground: true, &output)
    case .resume: resumeAll(&output)
    case .fillGap(let range): fillGap(range, &output)
    case .coverageRecorded(let interval): coverage.record(interval)
    case .requestRetention: requestRetention(&output)
    case .retentionFinished(let shapes, let snapshot): retentionFinished(shapes, snapshot, &output)
    default: break
    }
  }

  // MARK: - Plan

  private mutating func start(_ setup: SyncSetup, _ output: inout [SyncCommand]) {
    account = setup.account
    follows = setup.follows
    routes = setup.routes
    ownReadRelays = setup.ownReadRelays
    reservedSockets = setup.reservedSockets
    coverage = setup.coverage
    cannotServe = [:]
    windowStart = max(0, unixNow - config.initialWindow)
    apply(replan(), &output)
  }

  func replan() -> OutboxPlan {
    OutboxPlanner.plan(
      OutboxRequest(
        follows: follows, routes: routes, ownReadRelays: ownReadRelays, cannotServe: Set(cannotServe.keys),
        budget: config.budget, mobileData: config.mobileData, reservedSockets: reservedSockets, mode: config.mode,
        open: Set(statuses.filter { $0.value.link == .open }.keys), unavailable: Set(degraded.keys)))
  }

  /// Moves to a new plan: relays it drops stop, relays it adds or whose authors changed resume.
  mutating func apply(_ newPlan: OutboxPlan, _ output: inout [SyncCommand]) {
    let old = plan
    plan = newPlan
    output.append(.report(.planned(newPlan)))
    for relay in old.relays where newPlan.authorsByRelay[relay] == nil {
      stopRelay(relay, .replanned, &output)
      relays[relay] = nil
    }
    var changed: [RelayURL] = []
    for relay in newPlan.relays {
      let authors = newPlan.authorsByRelay[relay] ?? []
      if let state = relays[relay] {
        guard state.authors != authors else { continue }
        stopRelay(relay, .replanned, &output)
        relays[relay]?.authors = authors
      } else {
        relays[relay] = RelaySync(authors: authors)
      }
      changed.append(relay)
    }
    queueResume(OutboxPlanner.burstOrder(newPlan, budget: config.budget.resume).filter(changed.contains), &output)
  }

  private mutating func routeCannotServe(_ relay: RelayURL, reason: String, _ output: inout [SyncCommand]) {
    guard cannotServe[relay] == nil else { return }
    cannotServe[relay] = reason
    output.append(.report(.routeCannotServe(relay, reason: reason)))
    stopRelay(relay, .cannotServe, &output)
    apply(replan(), &output)
  }

  /// The relay can serve the account again: replanned with it, so its authors are read there (and are gaps until then).
  private mutating func routeUsable(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard cannotServe.removeValue(forKey: relay) != nil else { return }
    apply(replan(), &output)
  }

  // MARK: - Degraded relays

  /// The relay failed once more: at `degradeAfterFailures` consecutive failures it is degraded for the cooldown, and a
  /// batched replan moves its authors. A relay that fails again after its cooldown is degraded again at once.
  private mutating func noteFailures(
    _ relay: RelayURL, old: RelayStatus?, new: RelayStatus, _ output: inout [SyncCommand]
  ) {
    guard new.failures > (old?.failures ?? 0), new.failures >= max(1, config.degradeAfterFailures),
      degraded[relay] == nil
    else { return }
    let until = now + config.degradedCooldown
    degraded[relay] = until
    output.append(.scheduleTimer(.degraded(relay), at: until))
    scheduleReplan(&output)
  }

  private mutating func cooldownEnded(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard degraded.removeValue(forKey: relay) != nil else { return }
    scheduleReplan(&output)
  }

  /// One replan for every relay degraded or restored within the tick.
  private mutating func scheduleReplan(_ output: inout [SyncCommand]) {
    guard !replanScheduled else { return }
    replanScheduled = true
    output.append(.scheduleTimer(.replan, at: now + config.replanTick))
  }

  private mutating func batchedReplan(_ output: inout [SyncCommand]) {
    guard replanScheduled else { return }
    replanScheduled = false
    guard account != nil else { return }
    let newPlan = replan()
    // Another replan (a relay that cannot serve, or became usable) may have taken the change already.
    if newPlan != plan { apply(newPlan, &output) }
  }

  /// Cancels the relay's live stream and stops its ranges.
  mutating func stopRelay(_ relay: RelayURL, _ stop: RangeStop, _ output: inout [SyncCommand]) {
    cancelLive(relay, &output)
    relays[relay]?.liveWanted = false
    resumeQueue.removeAll { $0 == relay }
    dropHeld(stop, &output) { $0.relay == relay }
    for id in ranges.keys.sorted() where ranges[id]?.relay == relay {
      end(id, .stopped(stop), &output)
    }
  }

  // MARK: - Sessions

  private mutating func statusChanged(_ relay: RelayURL, _ status: RelayStatus, _ output: inout [SyncCommand]) {
    let old = statuses[relay]
    statuses[relay] = status
    noteFailures(relay, old: old, new: status, &output)
    let wasOpen = old?.link == .open
    let isOpen = status.link == .open
    guard let state = relays[relay] else { return }
    if wasOpen, !isOpen, state.live != nil {
      // The session would send the stream again on reconnect with its old `since`: cancel it, send a new one then.
      cancelLive(relay, &output)
      relays[relay]?.liveWanted = true
    }
    if status.link == .waiting, relays[relay]?.live == nil, pathAvailable, foreground {
      // An outbox relay is lazy: its session reconnects only while something is queued there. A stream queued while
      // it waits keeps that demand; the resume when it opens replaces it with a new `since`.
      submitLive(relay, &output)
    }
    let questionClosed = (old?.authQuestionOpen ?? false) && !status.authQuestionOpen
    // Open again, or an AUTH question that stalled its ranges was answered: the relay resumes.
    if isOpen, !wasOpen || questionClosed { reconnected(relay, &output) }
    yieldSlotsToPages(relay, &output)
    if status.authQuestionOpen, !(old?.authQuestionOpen ?? false) {
      for id in ranges.keys.sorted() where ranges[id]?.relay == relay {
        run(id, feeding: .authPending, &output)
      }
    }
  }

  /// The connection opened: the relay resumes (S2) unless a resume of it is paging or queued (the first connection
  /// of a resume, which waited for it); a stream cancelled when the connection went away goes out again with a new
  /// `since`. A relay that could not be reached when its resume ran resumes here. While retention waits or runs, the
  /// resume is queued and starts when retention finishes.
  private mutating func reconnected(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard let state = relays[relay], pathAvailable, foreground else { return }
    let resuming = ranges.values.contains { $0.relay == relay && $0.purpose == .resume }
    if !resuming, !resumeQueue.contains(relay) {
      queueResume([relay], &output)
    } else if state.liveWanted, state.live == nil {
      submitLive(relay, &output)
    }
  }

  private mutating func networkPath(available: Bool, _ output: inout [SyncCommand]) {
    guard available != pathAvailable else { return }
    pathAvailable = available
    if available {
      if foreground { resumeAll(&output) }
    } else {
      pauseAll(.networkPathDown, &output)
    }
  }

  private mutating func lifecycle(foreground: Bool, _ output: inout [SyncCommand]) {
    guard foreground != self.foreground else { return }
    self.foreground = foreground
    if foreground {
      if pathAvailable { resumeAll(&output) }
    } else {
      pauseAll(.background, &output)
    }
  }

  /// Stops every range and live stream and says why.
  private mutating func pauseAll(_ reason: PauseReason, _ output: inout [SyncCommand]) {
    output.append(.report(.paused(reason)))
    resumeQueue = []
    dropHeld(.paused(reason), &output) { _ in true }
    for relay in relays.keys.sorted() where relays[relay]?.live != nil {
      cancelLive(relay, &output)
      relays[relay]?.liveWanted = true
    }
    for id in ranges.keys.sorted() { end(id, .stopped(.paused(reason)), &output) }
  }

  // MARK: - Retention

  private mutating func requestRetention(_ output: inout [SyncCommand]) {
    guard retention == .idle else { return }
    retention = .pending
    startRetentionIfIdle(&output)
  }

  mutating func startRetentionIfIdle(_ output: inout [SyncCommand]) {
    guard retention == .pending, ranges.isEmpty else { return }
    retention = .running
    output.append(.runRetention)
  }

  private mutating func retentionFinished(
    _ shapes: [String], _ snapshot: CoverageSnapshot, _ output: inout [SyncCommand]
  ) {
    guard retention == .running else { return }
    retention = .idle
    coverage = snapshot
    for shape in shapes { output.append(.report(.undecodableCoverageShape(shape))) }
    let waiting = held
    held = []
    for range in waiting { startRange(range, &output) }
    pumpResume(&output)
  }
}
