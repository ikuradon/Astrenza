import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import StoreCore
import SyncCore

// The sync of a timeline in Home's place whose posts are not Home's (`SideSync`).
extension Sync {
  // MARK: - App API

  /// Reads this timeline beside Home, in place of the one opened before. It starts once the home sync runs and, for
  /// somebody's Home, once their follow list is known. `shownDownTo`: how far down its list went when it was last left.
  /// What is missing above that is a gap, also of people and on relays that came since; nil: never shown before.
  public func openTimeline(_ subject: TimelineSubject, shownDownTo: Int64? = nil) async -> TimelineSync {
    sides.asked += 1
    let number = sides.asked
    await enqueue(.side(.open(number, subject, shownDownTo: shownDownTo)))
    while !stopped, sides.opened < number { await withCheckedContinuation { refreshWaiters.append($0) } }
    return TimelineSync(self, number: number)
  }

  func sideAuthors(_ number: Int) -> [PublicKey]? { side?.number == number ? side?.result?.homeAuthors : nil }

  func sideStates(_ number: Int) -> AsyncStream<SyncState> {
    let (stream, continuation) = AsyncStream.makeStream(of: SyncState.self, bufferingPolicy: .bufferingNewest(1))
    // Between two inputs it may be behind its machine, and the list opens by the first one it reads.
    if !stopped, side?.number == number { followSide() }
    guard !stopped, let side, side.number == number else {
      continuation.finish()
      return stream
    }
    nextSubscriber += 1
    let subscriber = nextSubscriber
    self.side?.subscribers[subscriber] = continuation
    continuation.yield(side.state)
    continuation.onTermination = { [weak self] _ in Task { await self?.sideUnsubscribe(subscriber) } }
    return stream
  }

  private func sideUnsubscribe(_ subscriber: Int) { side?.subscribers[subscriber] = nil }

  // MARK: - The lanes

  /// The lane's machine takes calls: not after `stop()`, nor once the timeline was closed.
  func runs(_ lane: SyncLane) -> Bool { !stopped && (lane == .home || machine(lane) != nil) }

  func machine(_ lane: SyncLane) -> SyncMachine? {
    switch lane {
    case .home: machine
    case .side(let number): side?.number == number ? side?.machine : nil
    }
  }

  func calls(_ lane: SyncLane) -> SyncCalls {
    switch lane {
    case .home: calls
    case .side(let number): side?.number == number ? side?.calls ?? SyncCalls() : SyncCalls()
    }
  }

  func changeCalls(_ lane: SyncLane, _ change: (inout SyncCalls) -> Void) {
    switch lane {
    case .home: change(&calls)
    case .side(let number):
      guard var side, side.number == number else { return }
      change(&side.calls)
      self.side = side
    }
  }

  func state(_ lane: SyncLane) -> SyncState {
    switch lane {
    case .home: state
    case .side(let number): side?.number == number ? side?.state ?? SyncState() : SyncState()
    }
  }

  // MARK: - Opening and closing

  func perform(_ work: SideWork) async {
    switch work {
    case .open(let number, let subject, let shown): await openSide(number, subject, shownDownTo: shown)
    case .close(let number): if side?.number == number { await closeSide() }
    case .input(let number, let input):
      guard side?.number == number else { return }
      let fills = side?.machine?.fills
      await feedSide(input)
      let machine = side?.machine
      side?.calls.noteHandled(input, fillsBefore: fills, by: machine)
    }
  }

  private func openSide(_ number: Int, _ subject: TimelineSubject, shownDownTo: Int64?) async {
    if side != nil { await closeSide() }
    sides.opened = number
    side = SideSync(number: number, subject: subject, shownDownTo: shownDownTo)
    if subject.owner != nil { takeSnapshot(of: subject) }
    await startSide()
    await startPendingDiscovery()
  }

  /// Its requests, its timers and the sessions only it used end now; what it recorded stays.
  private func closeSide() async {
    // As before the background: what its streams brought counts as read, or it would be a gap when it opens again.
    await feedSide(.background)
    let requests = side?.requests ?? [:]
    dropSide()
    for (id, relay) in requests.sorted(by: { $0.key.raw < $1.key.raw }) { await pool.cancel(id, on: key(relay)) }
    if discoveryPerson != nil { await interruptBackgroundDiscovery() }
    if !stopped { await releaseQuerySessions() }
    await runRetentionIfDue()
    await startPendingDiscovery()
  }

  func dropSide() {
    for case .side(let timer) in timers.pendingKeys { timers.cancel(.side(timer)) }
    for continuation in (side?.subscribers ?? [:]).values { continuation.finish() }
    side = nil
  }

  /// The machine starts, with what the home sync knows of the sessions, the path and the app.
  func startSide() async {
    guard !stopped, homeRuns, let home = machine, side != nil, side?.machine == nil else { return }
    guard let routes = sideRoutes(), let subject = side?.subject else { return }
    sides.machines += 1
    var config = settings.syncConfig
    adjustConfig(&config)
    config = SideSync.config(config, for: subject)
    config.requestPrefix = "side\(sides.machines)"
    (config.mobileData, config.savesData) = (budget.isMobile, budget.savesData)
    side?.machine = SyncMachine(config: config)
    for (relay, status) in home.statuses.sorted(by: { $0.key < $1.key }) { await feedSide(.relayStatus(relay, status)) }
    if !foreground { await feedSide(.background) }
    if !pathAvailable { await feedSide(.networkPath(available: false)) }
    await feedSide(.meteredPath(meteredPath))
    if retention.isWanted { await feedSide(.requestRetention) }
    var setup = SyncSetup(
      account: sidePerson ?? account, follows: routes.follows, routes: routes.routes,
      ownReadRelays: routes.ownReadRelays, coverage: routes.coverage, reservedSockets: Set(home.plan.relays))
    let silent = await startSearch(as: config.requestPrefix)
    setup.cannotServe = home.cannotServe.merging(silent) { $1 }
    (setup.gone, setup.fallback) = (home.goneRelays, BootstrapRelays.fallback(settings.bootstrap))
    setup.shownFrom = min(side?.shownDownTo ?? .max, unixNow - config.initialWindow)
    await feedSide(.start(setup))
    await askWhoSearches()
    side?.state.discovery.phase = .finished
  }

  /// Whose Home or list it is.
  var sidePerson: PublicKey? { side?.subject.owner }

  // MARK: - Its machine

  /// After the home sync, which took `input`: what that holds on a relay leaves the rest to the timeline in its place.
  func sideHears(_ input: SyncInput, homeReplanned: Bool) async {
    if !stopped, input.isForEveryMachine, !asksInVain(input) { await feedSide(input) }
    if case .networkPath(available: true) = input { await askWhoSearches() }
    if !stopped, homeReplanned { await checkSideRoom() }
  }

  func feedSide(_ input: SyncInput) async {
    guard side?.machine != nil else { return }
    var input = input
    var isOwn = true
    if case .events(_, let id, _, _) = input { isOwn = side?.requests[id] != nil }
    if case .finished(_, let id, _) = input { side?.requests[id] = nil }
    if case .relayStatus(let relay, let status) = input { input = await noteSideRoom(relay, status) }
    guard var machine = side?.machine else { return }
    let mask = side?.mask
    var commands = machine.handle(mask?.masked(input, isOwn: isOwn) ?? input, now: now, unixTime: unixNow)
    leaveCrowdedRelays(&machine, &commands)
    side?.machine = machine
    for command in commands where !stopped { await executeSide(mask?.unmasked(command) ?? command) }
    await runRetentionIfDue()
    if !stopped { await releaseQuerySessions() }
  }

  /// The subscriptions the home sync leaves on a relay both read: it keeps those of its stream, and one for its pages.
  /// Neither machine knows what the other holds open, and a page queued behind the other's stream would never go out.
  private func sideRoom(_ relay: RelayURL, _ status: RelayStatus) -> Int {
    let homes = machine?.relays[relay] == nil ? 0 : max(1, machine?.streamRequests(on: relay) ?? 0) + 1
    return status.limits.maxSubscriptions - homes
  }

  /// The side machine is told of that room as if it were the relay's.
  private func noteSideRoom(_ relay: RelayURL, _ status: RelayStatus) async -> SyncInput {
    let room = sideRoom(relay, status)
    if let needed = side?.needs[relay], room >= needed {
      side?.needs[relay] = nil
      await feedSide(.routeUsable(relay))
    }
    var status = status
    status.limits.maxSubscriptions = max(1, room)
    return .relayStatus(relay, status)
  }

  /// The machine planned more people on a relay than its stream has room for, or any where there is none: they are read
  /// elsewhere.
  private func leaveCrowdedRelays(_ machine: inout SyncMachine, _ commands: inout [SyncCommand]) {
    var moved = false
    while let relay = machine.plan.relays.first(where: { isCrowded($0, for: machine) }) {
      side?.needs[relay] = machine.streamRequests(on: relay)
      commands += machine.handle(
        .routeCannotServe(relay, reason: LeftOutReason.noRoomWords), now: now, unixTime: unixNow)
      moved = true
    }
    // What no relay heard of yet does not go out only to be taken back.
    if moved { commands.dropTakenBack() }
  }

  private func isCrowded(_ relay: RelayURL, for side: SyncMachine) -> Bool {
    guard let status = machine?.statuses[relay] else { return false }
    return side.streamRequests(on: relay) > sideRoom(relay, status)
  }

  /// Home reads its relays for other people now.
  private func checkSideRoom() async {
    await feedSide(.othersRead(Set(machine?.plan.relays ?? [])))
    let relays = Set(side?.machine?.plan.relays ?? []).union(side?.needs.keys.map(\.self) ?? [])
    for relay in relays.sorted() {
      guard let status = machine?.statuses[relay] else { continue }
      await feedSide(.relayStatus(relay, status))
    }
  }

  private func executeSide(_ command: SyncCommand) async {
    guard let side else { return }
    switch command {
    case .submit(let relay, let spec):
      self.side?.requests[spec.id] = relay
      if await ensureQuerySession(relay, for: .request(spec.filters)), await pool.submit(spec, to: key(relay)) {
        return
      }
      let outcome = RequestOutcome(ends: spec.filters.map { _ in .refused("no session: session limit") })
      inbox.append(.side(.input(side.number, .finished(relay, spec.id, outcome))))
    case .cancel(let relay, let id):
      self.side?.requests[id] = nil
      await pool.cancel(id, on: key(relay))
    case .recordFilterShape, .recordCompleted, .withdrawCoverage: executeCoverage(command, of: .side(side.number))
    case .runRetention: self.side?.retentionReady = true
    case .scheduleTimer(let timer, let at): timers.schedule(.side(timer), at: at)
    case .cancelTimer(let timer): timers.cancel(.side(timer))
    // The daily look is Home's (`SyncConfig.looks`).
    case .look: break
    case .report(let report): sideReported(report, of: side)
    }
  }

  private func sideReported(_ report: SyncReport, of side: SideSync) {
    switch report {
    case .planned(let plan): self.side?.state.plan = PlanSummary(plan, routes: side.machine?.routes ?? [:])
    case .resumed(let relay, let result): pullsHear(.side(side.number), relay, answers: result.isAnswer)
    // The relays' diagnostics are the home sync's.
    default: break
    }
  }

  /// The timeline reads the relay, or has a request there.
  func sideUses(_ relay: RelayURL) -> Bool { sideRelays.contains(relay) }

  var sideRelays: Set<RelayURL> {
    guard let side else { return [] }
    return Set(side.machine?.plan.relays ?? []).union(side.requests.values).union(side.asksInformation)
  }

  /// The relay's session closed under the timeline (Home's plan dropped the relay, took the socket or opens the session
  /// again with its own role): what it held there goes out again.
  func sideSessionClosed(_ relay: RelayURL) {
    guard let side, sideUses(relay) else { return }
    self.side?.requests = side.requests.filter { $0.value != relay }
    inbox.append(.side(.input(side.number, .sessionReplaced(relay))))
  }

  func publishSide() {
    followSide()
    guard let side else { return }
    for continuation in side.subscribers.values { continuation.yield(side.state) }
  }

  private func followSide() {
    if let machine = side?.machine {
      side?.state.follow(machine, unixNow: unixNow)
      if let mask = side?.mask, let subject = side?.subject {
        let relays = relays(of: subject)
        let asked = side?.asksInformation ?? []
        let leftOut = mask.leftOut(of: relays.read, by: machine)
          .merging(relays.notOwn.map { ($0, .notOwn) }) { $1 }
          .merging(asked.map { ($0, .notConnected) }) { $1 }
        side?.state.leftOut = leftOut
        side?.state.sendsNoNews = Set(machine.search.streamsEnded.keys).intersection(relays.read)
          .subtracting(leftOut.keys)
      }
    }
    side?.state.mobileData = state.mobileData
    side?.state.picturesWait = state.picturesWait
    side?.state.meteredPath = meteredPath
  }

  // MARK: - Limits

  /// The socket cap and the relays Home may read, enforced by the pool together.
  static func sessionLimits(_ settings: SyncSettings, isMobile: Bool, savesData: Bool = false) -> SessionLimits {
    let config = settings.syncConfig
    return SessionLimits(
      socketCap: settings.socketCap,
      relayBudget: config.budget.relays(mobileData: isMobile, savesData: savesData, mode: config.mode))
  }

  /// Sockets the shell may hold now.
  var socketCap: Int { settings.socketCap }

  var sessionLimits: SessionLimits {
    Self.sessionLimits(settings, isMobile: budget.isMobile, savesData: budget.savesData)
  }
}
