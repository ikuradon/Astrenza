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
///   cooldowns are replanned in one batch per `replanTick`, not one replan per relay. No relay is degraded while the
///   failures look like our own network (no relay of the plan is open and more than half of the relays in the plan or
///   degraded are failing), and once they do, every degradation is lifted at once. No relay is degraded when that
///   would leave the plan without a relay (a plan of one relay). A relay whose connection opens is no longer
///   degraded, and the path coming back, the app coming to the foreground and a resume lift every degradation at once. Each lift
///   starts every relay's failure count afresh.
/// - Per relay: one live stream with `since` = the synced upper end minus 60 s (an upper end in the future is clamped
///   to now), cancelled when the connection goes away; while the relay waits to reconnect (and the path is up and the
///   app in the foreground) a stream is queued again, so the lazy session keeps a reason to reconnect, and the resume
///   when the relay opens replaces it with a new `since`. It is held back while ranges page there if it would take
///   every subscription slot, and goes out when they end unless the relay is closed for good. Paged ranges
///   (`RangePager`) each honour `limitsChanged` with a new pager and the observed page caps (a pager's proven cap is
///   recorded once when it stops; a larger page disproves it).
/// - Resume (S2, on every resume): each route pages its newest page down to its previous coverage; the completeness
///   confirmations belong to that page. Complete means no gap; more events mean a gap row for the rest. Resumes run at
///   most `budget.resume` relays at once, in `OutboxPlanner.burstOrder`. The reading position is not this machine's.
/// - Coverage is recorded only after EOSE and never over events that were not stored: a completed range records all of
///   it; a range out of pages, out of time (every range has a time limit) or stalled on a saturated second, and a gap
///   fill whose relay went away or silent or whose app paused, records per author the top every piece naming the
///   author fetched, from just above the newest of those pieces' oldest events and any second the relay was shown to
///   cut (`fetchedTops`). An author with an unfinished piece that has not shown its oldest event claims nothing. Other
///   stops record nothing.
/// - A live stream records each stretch every chunk was served without interruption (RelayCore's `streamServed` and
///   `streamInterrupted`), from when it went out (above a full backlog and any event the store did not write) to
///   `liveOverlap` before the last message heard from the relay on that connection, when the stretch ends: an
///   interruption, a drop, a cancel (background, resume, replan, slot yield) or a replaced session. AUTH voids it.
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
  /// Each relay's failure count when degradations were last lifted: only failures after it count toward degrading.
  var failureBase: [RelayURL: Int] = [:]
  /// Relays whose cooldown ended and that have not opened since: their next failure degrades them again.
  var failedAfterCooldown: Set<RelayURL> = []
  /// A batched replan is scheduled (`SyncTimer.replan`).
  var replanScheduled = false
  public internal(set) var relays: [RelayURL: RelaySync] = [:]
  /// The latest status of every relay session the shell reported, in the plan or not.
  public internal(set) var statuses: [RelayURL: RelayStatus] = [:]
  /// Where the home timeline starts: a relay with no coverage for its authors resumes down to here (set at start,
  /// `initialWindow` before it).
  public internal(set) var windowStart: Int64 = 0
  /// The oldest second an author's gaps may reach (set at start, `gapReach` before it, never after `windowStart`).
  public internal(set) var reachStart: Int64 = 0
  /// The coverage the store held when the sync started, and what newer discovery results added: where each author's
  /// gaps start below the window (`gapLowerBounds`). What this run records is not in it, so the floor changes only at a
  /// launch and when discovery adds a relay the run has not loaded: a relay dropped and added again does not change it.
  public internal(set) var storedCoverage: CoverageSnapshot
  /// The relays whose stored coverage `storedCoverage` holds: a relay a newer discovery result drops and adds again is
  /// loaded again with this run's pages in it, which it must not take.
  var storedRelays: Set<RelayURL> = []
  public internal(set) var ranges: [Int: SyncRange] = [:]
  public internal(set) var pageCaps = ObservedPageCaps()
  /// Mobile data mode now (from `config.mobileData` at start; `SyncInput.mobileData` changes it).
  public internal(set) var mobileData: Bool
  public internal(set) var pathAvailable = true
  public internal(set) var foreground = true
  var retention = RetentionPhase.idle
  var resumeQueue: [RelayURL] = []
  var held: [RangePlan] = []
  /// How gap fills stopped (UX-3).
  public internal(set) var gapStops = GapStopLog()
  /// Gap fills asked for (`SyncInput.fillGap`): the number of the last one.
  public internal(set) var fills = 0
  var owners: [RequestID: RequestOwner] = [:]
  /// Relays where another request of the shell waits for a subscription slot (`SyncInput.slotWanted`).
  var slotWanted: Set<RelayURL> = []
  var pageEvents: [RequestID: [Event]] = [:]
  /// When each relay last sent a message on its open connection (Unix seconds): the last moment its live stream is known
  /// to have been served (decision 0002, "Live coverage"). Cleared when the connection leaves open.
  var heard: [RelayURL: Int64] = [:]
  /// Live pieces the machine asked the shell to record that it has not confirmed (`coverageRecorded`): a resume and the
  /// next stream start above them, as they would above stored coverage, while the gaps count only what was confirmed.
  var unconfirmedLive: [CoverageInterval] = []
  var nextRange = 0
  var nextRequest = 0
  var now = Instant.zero
  var unixNow: Int64 = 0

  public init(config: SyncConfig = SyncConfig()) {
    self.config = config
    mobileData = config.mobileData
    coverage = CoverageSnapshot(kinds: config.kinds)
    storedCoverage = coverage
  }

  /// Paging may run: the path is up, the app is in the foreground and retention is not waiting or running.
  public var canPage: Bool { pathAvailable && foreground && retention == .idle }

  /// A resume runs: relays page their newest pages, or wait for the resume budget while the path is up and the app is
  /// in the foreground (pull-to-refresh spins while it does). Held paging (no path, the background) is not running.
  public var isResuming: Bool {
    ranges.values.contains { $0.purpose == .resume } || (!resumeQueue.isEmpty && pathAvailable && foreground)
  }

  /// `unixTime` is the wall time (Unix seconds) at `now`: ranges end there and live streams start from it.
  public mutating func handle(_ input: SyncInput, now: Instant, unixTime: Int64) -> [SyncCommand] {
    self.now = now
    unixNow = unixTime
    var output: [SyncCommand] = []
    switch input {
    case .start(let setup): start(setup, &output)
    case .relayStatus(let relay, let status): statusChanged(relay, status, &output)
    case .events(let relay, let id, let events, let unstored): received(relay, id, events, unstored: unstored, &output)
    case .finished(let relay, let id, let outcome): finished(relay, id, outcome, &output)
    case .routeCannotServe(let relay, let reason): routeCannotServe(relay, reason: reason, &output)
    case .routeUsable(let relay): routeUsable(relay, &output)
    case .timer(let timer): fired(timer, &output)
    case .mobileData(let on): mobileDataChanged(on, &output)
    case .routesChanged(let new): routesChanged(new, &output)
    default: app(input, &output)
    }
    return output
  }

  /// Mobile data mode turned on or off: one replan under the other budget.
  private mutating func mobileDataChanged(_ on: Bool, _ output: inout [SyncCommand]) {
    guard on != mobileData else { return }
    mobileData = on
    if account != nil { apply(replan(), &output) }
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
    case .resume:
      liftDegradations(&output)
      resumeAll(&output)
    case .fillGap(let range): fillGap(range, &output)
    case .coverageRecorded(let interval):
      coverage.record(interval)
      unconfirmedLive.removeAll { $0 == interval }
    case .requestRetention: requestRetention(&output)
    case .retentionFinished(let shapes, let snapshot): retentionFinished(shapes, snapshot, &output)
    default: sharedSessions(input, &output)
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
    storedCoverage = setup.coverage
    storedRelays = Self.relays(setup.routes, setup.ownReadRelays, setup.coverage)
    cannotServe = [:]
    windowStart = max(0, unixNow - config.initialWindow)
    reachStart = min(windowStart, max(0, unixNow - config.gapReach))
    apply(replan(), &output)
  }

  /// The plan for the current inputs, with `unavailable` (default: the degraded relays) left out.
  func replan(unavailable: Set<RelayURL>? = nil) -> OutboxPlan {
    OutboxPlanner.plan(
      OutboxRequest(
        follows: follows, routes: routes, ownReadRelays: ownReadRelays, cannotServe: Set(cannotServe.keys),
        budget: config.budget, mobileData: mobileData, reservedSockets: reservedSockets, mode: config.mode,
        open: Set(statuses.filter { $0.value.link == .open }.keys), unavailable: unavailable ?? Set(degraded.keys)))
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

  /// Cancels the relay's live stream and stops its ranges.
  mutating func stopRelay(_ relay: RelayURL, _ stop: RangeStop, _ output: inout [SyncCommand]) {
    // A relay that cannot serve the account may have sent its stream less: its piece counts for nothing.
    if stop == .cannotServe { voidPiece(relay) }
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
    // A relay that asks for AUTH may have sent an unauthenticated reader less: the stream's piece counts for nothing.
    if status.authQuestionOpen { voidPiece(relay) }
    if wasOpen, !isOpen, state.live != nil {
      // The session would send the stream again on reconnect with its old `since`: cancel it, send a new one then.
      cancelLive(relay, &output)
      relays[relay]?.liveWanted = true
    }
    if wasOpen, !isOpen { connectionLeft(relay, &output) }
    if status.link == .waiting, relays[relay]?.live == nil, pathAvailable, foreground {
      // An outbox relay is lazy: its session reconnects only while something is queued there. A stream queued while
      // it waits keeps that demand; the resume when it opens replaces it with a new `since`.
      submitLive(relay, &output)
    }
    // A stream queued while the relay was down goes out when it opens.
    if isOpen, !wasOpen, relays[relay]?.live != nil { relays[relay]?.liveSent = unixNow }
    let questionClosed = (old?.authQuestionOpen ?? false) && !status.authQuestionOpen
    // Open again, or an AUTH question that stalled its ranges was answered: the relay resumes.
    if isOpen, !wasOpen || questionClosed { reconnected(relay, &output) }
    if isOpen, !wasOpen { pageUpToLive(relay, &output) }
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
      liftDegradations(&output)
      if foreground { resumeAll(&output) }
    } else {
      pauseAll(.networkPathDown, &output)
    }
  }

  private mutating func lifecycle(foreground: Bool, _ output: inout [SyncCommand]) {
    guard foreground != self.foreground else { return }
    self.foreground = foreground
    if foreground {
      liftDegradations(&output)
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
    // The coverage read back holds every write that succeeded; a piece whose write failed stays unrecorded.
    unconfirmedLive = []
    // Retention may have evicted events of a running piece, and coverage never claims evicted events.
    for relay in relays.keys.sorted() { voidPiece(relay) }
    for shape in shapes { output.append(.report(.undecodableCoverageShape(shape))) }
    let waiting = held
    held = []
    for range in waiting { startRange(range, &output) }
    pumpResume(&output)
    // Pages up to a stream that could not start while retention ran (`canPage`) start now.
    for relay in relays.keys.sorted() { pageUpToLive(relay, &output) }
  }
}

extension SyncMachine {
  /// A newer discovery result: the follows, routes and own read relays it gives, the stored coverage of the relays it
  /// adds, and one replan. Before the start there is nothing to move: the shell starts with the newer result.
  private mutating func routesChanged(_ new: SyncRoutes, _ output: inout [SyncCommand]) {
    guard account != nil else { return }
    follows = new.follows
    routes = new.routes
    ownReadRelays = new.ownReadRelays
    for (relay, authors) in new.coverage.ranges.sorted(by: { $0.key < $1.key }) {
      let stored = !storedRelays.contains(relay)
      for (author, ranges) in authors {
        let shape = Filter(authors: [author], kinds: coverage.kinds).shape
        for range in ranges {
          let interval = CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound)
          coverage.record(interval)
          if stored { storedCoverage.record(interval) }
        }
      }
    }
    storedRelays.formUnion(Self.relays(new.routes, new.ownReadRelays, new.coverage))
    apply(replan(), &output)
  }

  /// The relays whose stored coverage a start or a newer discovery result carries: its routes, own read relays and
  /// the relays of its coverage.
  static func relays(
    _ routes: [PublicKey: AuthorRoute], _ ownReadRelays: [RelayURL], _ coverage: CoverageSnapshot
  ) -> Set<RelayURL> {
    Set(routes.values.flatMap(\.relays)).union(ownReadRelays).union(coverage.ranges.keys)
  }
}
