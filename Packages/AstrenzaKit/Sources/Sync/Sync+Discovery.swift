import AstrenzaCore
import Foundation
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

// Discovery (decision 0002, R10): the short-lived plan on the bootstrap relays. Its sessions have the discovery role (they
// count toward the socket cap, not the relay budget) and close when it finishes, unless the home plan uses the relay.
//
// Launch from the stored snapshot (decision 0002, M2b-L): the result saved when the last discovery finished is the
// result at once, the home sync starts from it, and discovery runs again in the background. A background result that
// reads like the one in use only renews the snapshot; one that differs is saved and the home sync moves to it.
extension Sync {
  /// How long after a discovery finished a pull to refresh starts another in the background.
  static let discoveryRefreshInterval = Interval.minutes(15)

  func perform(_ step: DiscoveryStep) async {
    switch step {
    case .start: await beginDiscovery()
    case .launch:
      await launchFromSnapshot()
      // What an earlier run left goes on now: its relays are known, whatever discovery still finds. From a snapshot the
      // home sync opens its relays first: a session the outbox opened may not ask the user about AUTH, and the event
      // would end there as refused.
      if discoveryResult == nil { await restoreOutbox() }
    case .ifDue: await discoverIfDue()
    case .personIfDue:
      askForPersonIfDue()
      await startPendingDiscovery()
    case .placeWaiting: await placeWaitingDiscovery()
    case .homeOpened:
      homeOpens = false
      await startPendingDiscovery()
    }
  }

  /// `person`: whose Home or list a timeline shows; `nil`: the account.
  func beginDiscovery(of person: PublicKey? = nil) async {
    // A discovery that is running goes on; a new one starts after it finished.
    if let phase = discovery?.phase, phase != .idle, phase != .done { return }
    discoveryPerson = person
    let list = person == nil ? nil : sideList
    // With a home sync on a result, that result stays until this one finished: the home sync goes on reading it. Nobody
    // waits for this one then, and it can ask relays that may be silent.
    let runsBehind = discoveryResult != nil && homeRuns
    let isOwnList = list?.address.pubkey == account
    discovery = DiscoveryMachine(
      account: person ?? account, bootstrap: settings.bootstrap,
      known: list.map { knownLists(for: $0.address) } ?? knownLists(of: person),
      requestBase: discoveryRequests, mode: readRule.mode,
      // The account's own lists are where it writes them.
      listRelays: person == nil ? nil : listRelays + (isOwnList ? writeRelays() : []),
      followLimit: person == nil ? nil : TimelineSubject.followLimit, list: list?.address,
      listHints: isOwnList ? ownListRelays() : settings.asksNamedRelays ? list?.hints ?? [] : [],
      accountRelays: person == nil && runsBehind ? ownListRelays() : [])
    discoveryCutShort = false
    guard person == nil else {
      side?.discoveryPending = false
      discoveryInBackground = true
      return await feedDiscovery(.start)
    }
    backgroundDiscoveryPending = false
    discoveryInBackground = runsBehind
    if discoveryInBackground {
      state.discovery.background = .idle
    } else {
      state.discovery = DiscoveryState()
    }
    await feedDiscovery(.start)
  }

  /// The stored snapshot as the result, discovery to follow once the home sync started; without a usable snapshot,
  /// discovery now.
  func launchFromSnapshot() async {
    guard discoveryResult == nil, discovery == nil else { return }
    let loaded: Result<DiscoverySnapshot, DiscoverySnapshot.Problem>?
    do {
      loaded = try store.discoverySnapshot(account: account, bootstrap: settings.bootstrap)
    } catch {
      note(.snapshotUnusable("the store could not be read: \(error)"))
      loaded = nil
    }
    switch loaded {
    case .success(let snapshot):
      var result = snapshot.result
      result.profile = try? store.events(matching: Filter(authors: [account], kinds: [0], limit: 1)).first
      await use(result, finishedAt: snapshot.finishedAt, source: .snapshot)
      backgroundDiscoveryPending = true
    case .failure(let problem):
      note(.snapshotUnusable(problem.description))
      await beginDiscovery()
    case nil:
      await beginDiscovery()
    }
  }

  /// Pull to refresh: a background discovery when the last one in this run finished more than 15 minutes ago, or none
  /// did, and none runs. The refresh does not wait for it.
  func discoverIfDue() async {
    guard discoveryResult != nil, !discoveryRunning || discoveryPerson != nil else { return }
    if let last = lastDiscoveryFinish, now - last <= Self.discoveryRefreshInterval { return }
    backgroundDiscoveryPending = true
    await startPendingDiscovery()
  }

  /// The app came back, or the network path did: relays that did not answer the discovery may do so now.
  func discoverAgainIfUnanswered() {
    if let discoveryResult, discoveryResult.answers != .enough { backgroundDiscoveryPending = true }
  }

  var discoveryRunning: Bool {
    if let phase = discovery?.phase { phase != .idle && phase != .done } else { false }
  }

  /// Starts the background discovery that waits, once the home sync runs, in the foreground with a path: first that of
  /// a person whose timeline has nothing to show yet, then, once Home opened, the account's, then any other.
  func startPendingDiscovery() async {
    guard !stopped, homeRuns, foreground, pathAvailable, !discoveryRunning else { return }
    let person = side?.discoveryPending == true ? sidePerson : nil
    if let person, side?.result == nil { return await beginDiscovery(of: person) }
    guard !homeOpens else { return }
    if backgroundDiscoveryPending {
      await beginDiscovery()
    } else if let person {
      await beginDiscovery(of: person)
    }
  }

  /// The background or a lost path: the background discovery ends without a result (the pool is about to close its
  /// sockets, so its answers would be missing, not unchanged) and waits to run again.
  func interruptBackgroundDiscovery() async {
    guard discoveryInBackground, let machine = discovery else { return }
    discoveryRequests = machine.requestNumber
    let person = discoveryPerson
    (discovery, discoveryPerson) = (nil, nil)
    discoveryInBackground = false
    state.discovery.background = nil
    timers.cancel(.discovery)
    nip05Queue = []
    waitingDiscovery = []
    let fetches = discoveryFetches.sorted { $0.key.raw < $1.key.raw }
    discoveryFetches = [:]
    wantSlots()
    for (id, relay) in fetches { await pool.cancel(id, on: key(relay)) }
    await closeDiscoverySessions()
    if person == nil { backgroundDiscoveryPending = true } else { side?.discoveryPending = true }
  }

  func feedDiscovery(_ input: DiscoveryMachine.Input) async {
    guard var machine = discovery else { return }
    let commands = machine.handle(input, now: now)
    discovery = machine
    discoveryRequests = machine.requestNumber
    if discoveryPerson != nil {
      // Relay diagnostics are about the account.
      side?.state.discovery.answers = machine.answers
    } else if discoveryInBackground {
      state.discovery.background = machine.phase == .done ? nil : machine.phase
    } else {
      state.discovery.phase = machine.phase == .done ? .finished : .running(machine.phase)
      state.discovery.answers = machine.answers
    }
    // A command list still running when `stop()` came is dropped there.
    for command in commands where !stopped { await executeDiscovery(command) }
  }

  private func executeDiscovery(_ command: DiscoveryMachine.Command) async {
    switch command {
    case .submit(let relay, let spec):
      // No session there: the fetch ends at once without an answer, as an unreachable relay's would.
      if await !submitDiscovery(relay, spec) { inbox.append(.discovery(.failed(spec.id))) }
    case .lookupNIP05(let authors) where discoveryPerson != nil:
      // The domains of people the account does not follow are not told that it reads them.
      inbox += authors.map { .discovery(.nip05($0, relays: nil)) }
    case .lookupNIP05(let authors):
      nip05Queue += authors
      startLookups()
    case .scheduleTimer(let at): timers.schedule(.discovery, at: at)
    case .cancelTimer: timers.cancel(.discovery)
    case .finished(let result): await discoveryFinished(result)
    }
  }

  // MARK: - Sockets

  /// Sends a discovery fetch, on the relay's session or a new discovery session. A background discovery takes only the
  /// sockets the home plan leaves under the cap: when none is free, an idle discovery session gives its socket, else a
  /// session by-id lookups alone use, else the fetch waits for one of discovery's busy sessions to end its fetches, and
  /// one that cannot be sent at all cuts the result short (its relay's lists would look absent, not unchanged). False
  /// when it cannot be sent at all.
  private func submitDiscovery(_ relay: RelayURL, _ spec: RequestSpec) async -> Bool {
    if await openDiscoverySession(relay, for: spec) {
      guard await pool.submit(spec, to: key(relay)) else { return false }
      discoveryFetches[spec.id] = relay
      wantSlots()
      return true
    }
    guard !stopped, discoveryInBackground else { return false }
    if busyDiscoverySessions.contains(where: { $0 != relay }) {
      waitingDiscovery.append((relay, spec))
      return true
    }
    discoveryCutShort = true
    return false
  }

  /// A session for a discovery fetch. A background discovery takes the socket of an idle discovery session first.
  /// Discovery keeps priority over by-id lookups: any discovery takes the socket of a session lookups alone use. Before
  /// the home sync runs, discovery has every other socket, and a relay that still gets none fails as an unreachable one
  /// does.
  private func openDiscoverySession(_ relay: RelayURL, for spec: RequestSpec) async -> Bool {
    let use = SessionUse.request(spec.filters)
    if mayOpen(relay, for: use) { await takeIdleSocket(for: relay) }
    if await ensureSession(relay, role: sessions[relay] ?? .discovery, for: use) { return true }
    guard !stopped, mayOpen(relay, for: use) else { return false }
    let idle =
      discoveryInBackground
      ? discoveryOnlySessions.first(where: { !busyDiscoverySessions.contains($0) && $0 != relay }) : nil
    if let idle {
      await closeSession(idle)
    } else if await !takeLookupSocket(for: relay) {
      return false
    }
    return await ensureSession(relay, role: .discovery, for: use)
  }

  /// A discovery fetch ended: the fetches waiting for a socket go out, in order, while sockets free.
  func placeWaitingDiscovery() async {
    while !stopped, discovery != nil, let (relay, spec) = waitingDiscovery.first {
      waitingDiscovery.removeFirst()
      if await openDiscoverySession(relay, for: spec) {
        if await pool.submit(spec, to: key(relay)) {
          discoveryFetches[spec.id] = relay
          wantSlots()
        } else {
          await feedDiscovery(.failed(spec.id))
        }
      } else if busyDiscoverySessions.contains(where: { $0 != relay }) {
        waitingDiscovery.insert((relay, spec), at: 0)
        return
      } else {
        if discoveryInBackground { discoveryCutShort = true }
        await feedDiscovery(.failed(spec.id))
      }
    }
  }

  /// Sessions held for discovery alone: discovery role, no relay of the home plan, and no query on it (a query holds
  /// it until it ended).
  var discoveryOnlySessions: [RelayURL] {
    let planned = Set(machine?.plan.relays ?? [])
    return sessions.filter {
      $0.value == .discovery && !planned.contains($0.key) && !queryUses($0.key) && !sideUses($0.key)
    }.keys.sorted()
  }

  /// Relays with a discovery fetch running.
  var busyDiscoverySessions: Set<RelayURL> { Set(discoveryFetches.values) }

  private func closeDiscoverySessions() async {
    // One a question was asked on a moment ago stays for the next (`releaseQuerySessions`).
    for relay in discoveryOnlySessions
    where queryStreams.idle.since[relay].map({ $0 + IdleSessions.stay <= now }) ?? true { await closeSession(relay) }
  }

  /// The home sync's relays a discovery fetch runs on want a subscription slot (`SyncInput.slotWanted`): a live stream
  /// that holds every slot there yields, as it does for pages, so the fetch is never queued behind it for good. A relay
  /// stays wanted until the background run ends: the discovery fetches there in steps, and letting the stream back in
  /// between them would close and send it again for each step. Queued after the work running now, like the
  /// discovery's own failures.
  func wantSlots() {
    let fetching = Set(discoveryFetches.values)
    let kept = discoveryInBackground ? slotsWanted : []
    let wanted = fetching.union(kept).filter { machine?.relays[$0] != nil || side?.machine?.relays[$0] != nil }
    for relay in wanted.subtracting(slotsWanted).sorted() { inbox.append(.sync(.slotWanted(relay, true))) }
    for relay in slotsWanted.subtracting(wanted).sorted() { inbox.append(.sync(.slotWanted(relay, false))) }
    slotsWanted = wanted
  }

  /// The relay's session closed under discovery fetches (a replan dropped the relay, the home sync took the socket):
  /// the pool ends nothing it held, so each fetch fails here, as an unreachable relay's would, and the fetches that
  /// waited for a socket are placed. A background discovery's result is cut short: those lists would read as absent.
  func discoverySessionClosed(_ relay: RelayURL) {
    let ended = discoveryFetches.filter { $0.value == relay }.keys.sorted { $0.raw < $1.raw }
    guard !ended.isEmpty else { return }
    for id in ended {
      discoveryFetches[id] = nil
      inbox.append(.discovery(.failed(id)))
    }
    if discoveryInBackground { discoveryCutShort = true }
    wantSlots()
    inbox.append(.discoveryStep(.placeWaiting))
  }

  // MARK: - The result

  private func discoveryFinished(_ result: DiscoveryResult) async {
    nip05Queue = []
    waitingDiscovery = []
    discoveryFetches = [:]
    let background = discoveryInBackground
    discoveryInBackground = false
    let person = discoveryPerson
    discoveryPerson = nil
    wantSlots()
    state.discovery.background = nil
    defer { discoveryCutShort = false }
    if person != nil {
      await personFound(result, cutShort: discoveryCutShort)
    } else if background, discoveryCutShort || result.answers == .none {
      // Not a finished discovery for pull to refresh's rule: the next pull runs one again.
      note(.backgroundDiscoveryCutShort)
    } else {
      // Nor is one that found no follow list because relays were silent, though Home shows what there is.
      if result.answers == .enough { lastDiscoveryFinish = now }
      if result.answers != .none { save(DiscoverySnapshot(result: result, finishedAt: unixNow)) }
      if background, let old = discoveryResult {
        await replace(old, with: result)
      } else {
        await use(result, finishedAt: unixNow, source: .discovery)
      }
    }
    await closeDiscoverySessions()
    await startPendingDiscovery()
  }

  /// A background result: one that reads like the result in use only renews it; one that differs moves the home sync to
  /// its follows and routes in one replan, and a change of follows is counted for the timeline.
  private func replace(_ old: DiscoveryResult, with result: DiscoveryResult) async {
    await use(result, finishedAt: unixNow, source: .discovery)
    guard !old.readsLike(result) else { return }
    state.discovery.changes += 1
    if Set(old.homeAuthors) != Set(result.homeAuthors) { state.discovery.followsChanges += 1 }
    guard let machine, homeRuns else { return }
    let known = Set(machine.routes.values.flatMap(\.relays)).union(machine.ownReadRelays)
    let relays = Set(result.routes.values.flatMap(\.relays)).union(result.ownReadRelays).subtracting(known)
    await feedSync(
      .routesChanged(
        SyncRoutes(
          follows: result.follows, routes: result.routes, ownReadRelays: result.ownReadRelays,
          coverage: loadCoverage(relays.sorted(), kinds: machine.config.kinds))))
    pendingReroles.formUnion(misroledSessions())
    await reroleSessions()
    if Set(old.ownReadRelays) != Set(result.ownReadRelays) { await moveSide() }
  }

  private func use(_ result: DiscoveryResult, finishedAt: Int64, source: DiscoveryState.ResultSource) async {
    discoveryResult = result
    state.discovery.phase = .finished
    state.discovery.account = AccountSummary(result)
    state.discovery.source = source
    state.discovery.finishedAt = finishedAt
    state.discovery.isUnanswered = result.answers == .none
    await updateOwnRelays()
  }

  private func save(_ snapshot: DiscoverySnapshot) {
    do {
      try store.save(snapshot, account: account)
    } catch {
      note(.snapshotSaveFailed("\(error)"))
    }
  }

  // MARK: - NIP-05 (route step 3)

  /// Starts queued lookups up to the concurrency limit. Each reads the author's NIP-05 address from the newest kind 0
  /// in the store (discovery fetched it) and answers with the verified relays, or nil.
  func startLookups() {
    while !stopped, nip05Running < max(1, environment.nip05Concurrency), !nip05Queue.isEmpty {
      let author = nip05Queue.removeFirst()
      guard let address = nip05Address(of: author) else {
        inbox.append(.discovery(.nip05(author, relays: nil)))
        continue
      }
      nip05Running += 1
      let resolver = environment.nip05
      track { [weak self] in
        let relays = try? await resolver.verify(address, names: author)
        await self?.lookupEnded(author, relays: relays)
      }
    }
  }

  private func lookupEnded(_ author: PublicKey, relays: [String]?) async {
    nip05Running -= 1
    startLookups()
    await enqueue(.discovery(.nip05(author, relays: relays)))
  }

  private func nip05Address(of author: PublicKey) -> NIP05Address? {
    let profile = try? store.events(matching: Filter(authors: [author], kinds: [0], limit: 1)).first
    return profile.flatMap(ProfileMetadata.init(event:))?.nip05.flatMap(NIP05Address.init)
  }
}
