import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

// The home sync: the sync machine's inputs from the pool, the app and the store, and its commands.
extension Sync {
  /// The home sync runs: the machine was started (`startHome()`).
  var homeRuns: Bool { machine?.account != nil }

  func beginHome() async {
    // The machine already had the lifecycle, the path and every session's status: it starts paused when it should,
    // and plans with what it knows of the sessions.
    guard let result = discoveryResult, let machine, machine.account == nil else { return }
    let relays = Set(result.routes.values.flatMap(\.relays)).union(result.ownReadRelays)
    // A query's session is no reserved socket: the home plan comes first and takes it when it needs it.
    let reserved = Set(sessions.filter { $0.value == .discovery }.keys).subtracting(queryOnlySessions)
    let setup = SyncSetup(
      account: account, follows: result.follows, routes: result.routes, ownReadRelays: result.ownReadRelays,
      coverage: loadCoverage(relays.sorted(), kinds: machine.config.kinds), reservedSockets: reserved)
    await feedSync(.start(setup))
    await restoreOutbox()
    // A launch from the snapshot: discovery runs now, in the sockets the plan left.
    await startPendingDiscovery()
  }

  /// The degraded relays with the end of their cooldown as a wall time, for relay diagnostics.
  func showDegraded(_ machine: SyncMachine) {
    for relay in state.relays.keys where state.relays[relay]?.degradedUntil != nil && machine.degraded[relay] == nil {
      state.relays[relay]?.degradedUntil = nil
    }
    let now = self.now
    let unixNow = self.unixNow
    for (relay, until) in machine.degraded {
      updateRelay(relay) { $0.degradedUntil = unixNow + (until - now).milliseconds / 1000 }
    }
  }

  /// Mobile data mode on or off (R7; the app decides from the setting and the network path): the pool's relay budget
  /// and the plan follow the mobile data budget, or the normal one again. The pool's limit changes first: a lower one
  /// refuses no session the new plan keeps, since a new plan closes the relays it drops before it opens others.
  public func setMobileData(_ on: Bool) async {
    guard !stopped, on != state.mobileData else { return }
    state.mobileData = on
    await pool.setSessionLimits(Self.sessionLimits(settings, mobileData: on))
    await enqueue(.sync(.mobileData(on)))
  }

  /// Keeps the lifecycle and path values the shell handled, for discovery.
  func remember(_ input: SyncInput) {
    switch input {
    case .foreground: foreground = true
    case .background: foreground = false
    case .networkPath(let available): pathAvailable = available
    case .meteredPath(let metered): meteredPath = metered
    case .gapsOnScreen(let ranges): gapsOnScreen = ranges
    default: break
    }
  }

  /// The stored coverage of the relays, relay by relay: a relay whose coverage cannot be read (a stored shape that does
  /// not decode) starts with none, which only fetches more, and is noted.
  func loadCoverage(_ relays: [RelayURL], kinds: [Int]) -> CoverageSnapshot {
    let (snapshot, unreadable) = CoverageSnapshot.loadEachRelay(
      from: store, account: account, relays: relays, kinds: kinds)
    noteUnreadable(unreadable)
    return snapshot
  }

  private func noteUnreadable(_ unreadable: [RelayURL: String]) {
    for (relay, error) in unreadable.sorted(by: { $0.key < $1.key }) {
      note(.coverageStoreFailed("\(relay): \(error)"))
    }
  }

  func feedSync(_ input: SyncInput) async {
    guard var machine else { return }
    let resumingBefore = resumingRelays(machine)
    let commands = machine.handle(input, now: now, unixTime: unixNow)
    self.machine = machine
    // A relay that starts a resume round starts a new list of group results, once per input: every group of a round
    // may end inside this one input.
    var roundsStarted = resumingRelays(machine).subtracting(resumingBefore)
    for relay in roundsStarted {
      updateRelay(relay) { $0.resumeResults = [] }
    }
    state.paused = machine.pathAvailable ? (machine.foreground ? nil : .background) : .networkPathDown
    // A command list still running when `stop()` came is dropped there.
    commandLists += 1
    var replanned = false
    for command in commands where !stopped {
      switch command {
      case .report(.planned(let plan)):
        replanned = true
        await planned(plan, machine: machine)
      case .report(.queryEnded(let id, let end)): await queryEnded(id, end)
      case .report(.queryFound(let id, _, let events)): await queryFound(id, events)
      default: await executeSync(command, resumingBefore: resumingBefore, roundsStarted: &roundsStarted)
      }
    }
    commandLists -= 1
    if retentionDue, !stopped {
      retentionDue = false
      await runRetention()
    }
    // A plan keeps the role of a relay's open session (`planned`): one a query opened before the start or before this
    // plan has the discovery role, so it is opened again with its plan role, once no query uses it.
    if replanned, !stopped {
      pendingReroles.formUnion(misroledSessions())
      await reroleSessions()
    }
    if !stopped { await releaseQuerySessions() }
  }

  private func resumingRelays(_ machine: SyncMachine) -> Set<RelayURL> {
    Set(machine.ranges.values.filter { $0.purpose == .resume }.map(\.relay))
  }

  /// A new plan: its diagnostics, and a session for each of its relays (the account's own read relays keep theirs
  /// open, outbox ones connect on demand). The sessions of relays it dropped close first: they still count toward the
  /// pool's relay budget, which would refuse a replacement relay at the budget. Their requests' later `cancel`
  /// commands find no session and do nothing.
  private func planned(_ plan: OutboxPlan, machine: SyncMachine) async {
    state.plan = PlanSummary(plan, routes: machine.routes)
    let dropped = sessions.keys.filter { relay in
      sessions[relay] != .discovery && !plan.relays.contains(relay)
    }
    for relay in dropped.sorted() {
      updateRelay(relay) { $0.authors = 0 }
      await closeSession(relay)
    }
    for relay in plan.relays {
      updateRelay(relay) { $0.authors = plan.authorsByRelay[relay]?.count { $0 != plan.ownAuthor } ?? 0 }
      _ = await ensureHomeSession(relay, role: sessions[relay] ?? role(of: relay))
    }
  }

  func role(of relay: RelayURL) -> RelayRole {
    (machine?.ownReadRelays.contains(relay) ?? false) ? .own : .outbox
  }

  private func executeSync(
    _ command: SyncCommand, resumingBefore: Set<RelayURL>, roundsStarted: inout Set<RelayURL>
  ) async {
    switch command {
    case .submit(let relay, let spec):
      let query = spec.id.isQuery
      let opened =
        query
        ? await ensureQuerySession(relay) : await ensureHomeSession(relay, role: sessions[relay] ?? role(of: relay))
      guard opened, await pool.submit(spec, to: key(relay)) else {
        // No session there (the session limits refused it): the request ends at once as refused.
        let outcome = RequestOutcome(ends: spec.filters.map { _ in .refused("no session: session limit") })
        inbox.append(.sync(.finished(relay, spec.id, outcome)))
        return
      }
      if query { queryStreams.requests[spec.id] = (relay, spec.filters.count) }
    case .cancel(let relay, let id):
      queryStreams.requests[id] = nil
      await pool.cancel(id, on: key(relay))
    case .recordFilterShape, .recordCompleted, .withdrawCoverage: executeCoverage(command)
    case .runRetention: retentionDue = true
    case .scheduleTimer(let timer, let at): timers.schedule(.sync(timer), at: at)
    case .cancelTimer(let timer): timers.cancel(.sync(timer))
    case .report(let report): reported(report, resumingBefore: resumingBefore, roundsStarted: &roundsStarted)
    }
  }

  private func reported(_ report: SyncReport, resumingBefore: Set<RelayURL>, roundsStarted: inout Set<RelayURL>) {
    switch report {
    case .planned, .coverageCut, .liveUnstored, .queryEnded, .queryFound: break
    case .live(let relay, let since): updateRelay(relay) { $0.liveSince = since }
    case .liveEnded(let relay, _): updateRelay(relay) { $0.liveSince = nil }
    case .resumed(let relay, let result):
      // A round that started and ended inside this input (nothing to page, or every group stalled at once) starts its
      // list at its first result.
      if !resumingBefore.contains(relay), roundsStarted.insert(relay).inserted {
        updateRelay(relay) { $0.resumeResults = [] }
      }
      updateRelay(relay) { $0.resumeResults.append(result) }
    case .rangeStopped(let relay, let range, let stop):
      updateRelay(relay) { diagnostics in
        diagnostics.rangeStops.append(RangeStopNote(range: range, stop: stop))
        diagnostics.rangeStops = Array(diagnostics.rangeStops.suffix(RelayDiagnostics.listLimit))
      }
    case .paused: break  // `state.paused` follows the machine's path and lifecycle.
    case .routeCannotServe(let relay, let reason): updateRelay(relay) { $0.cannotServe = reason }
    case .undecodableCoverageShape(let shape): note(.undecodableCoverageShape(shape))
    }
  }

  // MARK: - Retention

  /// The retention slot, after the commands of the input that opened it: eviction under the requested policy with the
  /// coverage read back in its transaction, fed to the machine (`retentionFinished`) as soon as that call returns and
  /// before any other input, so the machine never holds coverage over evicted events. The `event_seen` sweep follows
  /// as its own store call. Coverage writes still queued are taken first: the read back already holds them.
  private func runRetention() async {
    let queued = inbox.filter(\.isCoverageRecorded)
    inbox.removeAll(where: \.isCoverageRecorded)
    for case .sync(let input) in queued { await feedSync(input) }
    guard let machine else { return }
    var policy = retentionPolicy ?? RetentionPolicy(before: Int64.min, accounts: [])
    // Whatever the policy names, the account keeps what it wrote, and the reactions, reposts and deletions its screens
    // show as its own (`OwnActivity`).
    policy.accounts.insert(account)
    let relays = Set(machine.routes.values.flatMap(\.relays)).union(machine.ownReadRelays).union(machine.plan.relays)
    let outcome: StoreWriter.EvictionOutcome
    do {
      outcome = try await writer.evict(policy, account: account, relays: relays.sorted(), kinds: machine.config.kinds)
    } catch {
      note(.retentionFailed("\(error)"))
      // The eviction's transaction failed: nothing changed, and the machine keeps the coverage it holds.
      await feedSync(.retentionFinished(undecodableShapes: [], coverage: self.machine?.coverage ?? machine.coverage))
      return
    }
    guard !stopped else { return }
    noteUnreadable(outcome.unreadable)
    await feedSync(
      .retentionFinished(undecodableShapes: outcome.report.undecodableShapes, coverage: outcome.coverage))
    inbox.append(.sweep(evicted: outcome.report.evicted.count, shrunkCoverage: outcome.report.shrunkCoverage))
  }

  /// The slot's `event_seen` sweep (bounded; the next slot goes on), then the slot's note.
  func sweep(evicted: Int, shrunkCoverage: Int) async {
    var swept = 0
    switch await writer.sweep() {
    case .success(let count): swept = count
    case .failure(let failure): note(.retentionFailed("event_seen sweep: \(failure.description)"))
    }
    note(.retention(evicted: evicted, shrunkCoverage: shrunkCoverage, sweptRelayRecords: swept))
  }

  // MARK: - Stored events

  /// Every batch of events the store inserts from now on, the account's and discovery's alike (not duplicates). A
  /// timeline subscribes before it reads its first page from the store, so nothing stored in between is missed; what
  /// both bring is a duplicate the materializer ignores. An empty batch marks the end of what a `refresh()` stored.
  public func storedEvents() async -> AsyncStream<[Event]> {
    await writer.storedEvents()
  }

  /// `storedEvents()`, with the number of refresh marks sent before it: its n-th empty batch is mark `marksBefore + n`,
  /// the number `refresh()` and `fillGap` return for theirs.
  public func storedEventsCountingMarks() async -> StoredEvents {
    await writer.storedEventsCountingMarks()
  }

  // MARK: - Pool output

  func poolEvents(_ events: [PoolEvent]) async {
    for event in events { await poolEvent(event) }
    unstored = []
  }

  private func poolEvent(_ event: PoolEvent) async {
    if let relay = event.relay(of: account) { record(event, relay: relay) }
    switch event {
    case .status(let key, let status) where key.account == account:
      await feedSync(.relayStatus(key.relay, RelayStatus(status)))
      await outboxHears(of: key.relay)
    case .events(let key, let id, let verified) where key.account == account:
      await received(verified.map(\.event), id: id, relay: key.relay)
    case .finished(let key, let id, let outcome) where key.account == account:
      await finished(id, relay: key.relay, outcome: outcome)
    default: await streamReport(event)
    }
  }

  func otherPoolEvent(_ event: PoolEvent) async {
    switch event {
    case .routeCannotServe(let key, let reason) where key.account == account:
      await feedSync(.routeCannotServe(key.relay, reason: reason))
    case .storeFailed(let relay, let ids, let error):
      unstored.formUnion(ids)
      note(.storeFailed(relay, events: ids.count, error: error))
    case .outage(let value): state.outage = value
    case .published(let key, let id, let accepted, let reason) where key.account == account:
      await outboxAnswered(key.relay, id, accepted: accepted, reason: reason)
    // `sessionClosed` only reports a close the shell made, through the pool's pipeline: it may come after the shell
    // reopened the relay's session, so it never changes `sessions`. It comes after every status of the closed session,
    // so a status that was queued before the shell's close and fed back is dropped here, unless the relay has a
    // session again.
    case .sessionClosed(let key) where key.account == account:
      if sessions[key.relay] == nil { forgetStatus(of: key.relay) }
    default: await authReport(event)
    }
  }

  private func finished(_ id: RequestID, relay: RelayURL, outcome: RequestOutcome) async {
    if ProfileLookups.isLookup(id) {
      profileRequestFinished(id, outcome: outcome)
    } else if NoteLookups.isLookup(id) {
      await noteRequestFinished(id, outcome: outcome)
    } else if outboxWork.lists.asks(id) {
      await listRequestFinished(id)
    } else if id.isDiscovery {
      discoveryFetches[id] = nil
      wantSlots()
      // Only an answer (EOSE on every filter) says what the relay holds; any other end leaves its authors to the next
      // step (decision 0002, cheap refetch).
      await feedDiscovery(outcome.allEOSE ? .finished(id) : .failed(id))
      await placeWaitingDiscovery()
      await reroleSessions()
    } else {
      queryStreams.requests[id] = nil
      await feedSync(.finished(relay, id, outcome))
    }
  }

  /// Verified events of a request: discovery's, or the sync's with the ones the store did not write.
  private func received(_ events: [Event], id: RequestID, relay: RelayURL) async {
    await relayListsReceived(events)
    await outboxReceived(events)
    guard !id.isDiscovery else { return await feedDiscovery(.events(id, events)) }
    // A profile or note lookup's events are in the store already, unless their write failed; no machine reads them.
    guard !ProfileLookups.isLookup(id), !NoteLookups.isLookup(id), !outboxWork.lists.asks(id) else {
      if NoteLookups.isLookup(id) { noteEventsReceived(events, id: id) }
      return updateRelay(relay) { $0.events += events.count }
    }
    // Every request that delivers a failed id learns it: two relays, or two ranges on one relay, may bring the same
    // event in one batch.
    let failed = events.map(\.id).filter { unstored.contains($0) }
    updateRelay(relay) {
      $0.events += events.count
      $0.unstored += failed.count
    }
    await feedSync(.events(relay, id, events, unstored: failed))
  }

  /// Relay diagnostics from the pool's output.
  private func record(_ event: PoolEvent, relay: RelayURL) {
    switch event {
    case .status(_, let status):
      updateRelay(relay) {
        $0.link = RelayStatus(status).link
        $0.authQuestionOpen = status.authQuestionOpen
        $0.failures = status.failures
      }
    case .diagnostic(_, let diagnostic):
      updateRelay(relay) { diagnostics in
        diagnostics.notices.append("\(diagnostic)")
        diagnostics.notices = Array(diagnostics.notices.suffix(RelayDiagnostics.listLimit))
      }
    case .health(_, let health): updateRelay(relay) { $0.health = health }
    case .information(_, let document):
      updateRelay(relay) {
        $0.information = document == nil ? .unreadable : .read
        $0.searches = document?.supportedNIPs.contains(50) ?? false
      }
    default: break
    }
  }
}

extension RelayStatus {
  /// The sync machine's view of a pool session's status.
  init(_ status: SessionStatus) {
    let link: Link =
      switch status.phase {
      case .idle: .idle
      case .connecting: .connecting
      case .open: .open
      case .waiting: .waiting
      case .offline: .offline
      case .background: .background
      case .closedForGood: .closedForGood
      }
    self.init(
      link: link, authQuestionOpen: status.authQuestionOpen, limits: status.limits, learned: status.learned,
      failures: status.failures)
  }
}

extension PoolEvent {
  /// The relay this output is about, for the account's sessions (and NIP-11, which is per relay).
  func relay(of account: PublicKey) -> RelayURL? {
    switch self {
    case .status(let key, _), .diagnostic(let key, _), .health(let key, _):
      key.account == account ? key.relay : nil
    case .information(let relay, _): relay
    default: nil
    }
  }
}

extension RequestID {
  /// The discovery machine numbers its requests `discovery-n`; the sync machine's, the profile and note lookups' and the
  /// author pages' never start so.
  var isDiscovery: Bool { raw.hasPrefix("discovery-") }
}

extension Sync.Work {
  var isCoverageRecorded: Bool {
    if case .sync(.coverageRecorded) = self { true } else { false }
  }
}
