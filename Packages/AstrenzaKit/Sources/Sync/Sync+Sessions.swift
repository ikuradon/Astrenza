import AstrenzaCore
import RelayCore
import RelayPool
import SyncCore

// Timers, and the sessions the shell opened.
extension Sync {
  enum TimerKey: Hashable, Sendable {
    case sync(SyncTimer)
    case side(SyncTimer)
    case discovery
    case profileLookup(Int)
    /// The deadline of a by-id lookup's wave.
    case noteLookup(Int)
    case indexes(IndexTimer)
    case outbox
    /// The time limit of a lookup of relay lists for the outbox.
    case listLookup(Int)
    /// The time limit of the question whether a relay has a post.
    case postCheck(RequestID)
    /// The time limit of the question how much a relay has.
    case relayCount(RequestID)
    /// The phone has been on its new network long enough (`NetworkBudget`).
    case budget
    /// A session nobody uses closes (`IdleSessions`).
    case idleSessions
  }

  /// A timer's wake-up, fed only when it is still the pending timer of its key (a stale one is dropped).
  func fired(_ key: TimerKey, token: TimerToken) async {
    guard timers.fire(key, token: token) else { return }
    switch key {
    case .sync(let timer): await feedSync(.timer(timer))
    case .side(let timer): await feedSide(.timer(timer))
    case .discovery: await feedDiscovery(.timer)
    case .indexes(let timer): await fired(timer)
    case .outbox: await feedOutbox(.timer)
    case .budget: await settleBudget()
    case .idleSessions: await idleSessionsExpired()
    default: await lookupExpired(key)
    }
  }

  private func lookupExpired(_ key: TimerKey) async {
    switch key {
    case .profileLookup(let lookup): await profileLookupExpired(lookup)
    case .noteLookup(let lookup): await noteLookupExpired(lookup)
    case .listLookup(let lookup): await listLookupExpired(lookup)
    case .postCheck(let request): await checkExpired(request)
    case .relayCount(let request): await countExpired(request)
    default: break
    }
  }

  /// The session of the relay, opened with the role when there is none. False when the pool's session limits refused
  /// it, when the relay may not be read for this use (`mayOpen`), and after `stop()`.
  func ensureSession(_ relay: RelayURL, role: RelayRole, for use: SessionUse = .posts) async -> Bool {
    guard !stopped, mayOpen(relay, for: use) else { return false }
    if sessions[relay] != nil, await pool.hasSession(key(relay)) { return true }
    let key = await pool.openSession(
      relay: relay, account: account, role: role, rememberedAuthAnswer: authAnswer(for: relay))
    if let beforeSessionCheck { await beforeSessionCheck() }
    let accepted = await pool.hasSession(key)
    // No await from this check until the session is recorded below.
    if stopped {
      // `stop()` came while the open or the check was in flight and could not see this session: close it again.
      await pool.closeSession(key)
      return false
    }
    guard accepted else {
      updateRelay(relay) { $0.sessionRefused = true }
      return false
    }
    sessions[relay] = role
    updateRelay(relay) {
      $0.role = role
      $0.sessionRefused = false
    }
    return true
  }

  /// A session for the home sync, which comes before discovery, queries and by-id lookups: when the socket cap refuses
  /// it, one nobody uses gives its socket, else an idle session held for discovery alone, else one by-id lookups alone use (their requests
  /// there end unanswered), else a busy discovery one (taking it cuts the background discovery short, so its result is
  /// not used), else one queries use (their requests there end as refused).
  func ensureHomeSession(_ relay: RelayURL, role: RelayRole) async -> Bool {
    if mayOpen(relay, for: .posts) { await takeIdleSocket(for: relay) }
    if await ensureSession(relay, role: role) { return true }
    guard !stopped, sessions.count >= socketCap, mayOpen(relay, for: .posts) else { return false }
    let discovery = discoveryOnlySessions.filter { $0 != relay }
    guard
      let victim = discovery.first(where: { !busyDiscoverySessions.contains($0) })
        ?? lookupOnlySessions.first(where: { $0 != relay }) ?? discovery.first
        ?? queryOnlySessions.first(where: { $0 != relay })
    else { return false }
    if busyDiscoverySessions.contains(victim), discoveryInBackground { discoveryCutShort = true }
    await closeSession(victim)
    return await ensureSession(relay, role: role)
  }

  /// The home plan's relays whose session has another role than the plan gives them: discovery's sessions are lazy and
  /// outside the relay budget, an outbox one is not kept open as the account's own read relays are.
  func misroledSessions() -> Set<RelayURL> {
    guard let machine else { return [] }
    return Set(machine.plan.relays.filter { relay in sessions[relay].map { $0 != role(of: relay) } ?? false })
  }

  /// The sessions a swap left with another role (`pendingReroles`) are opened again with their plan role once no
  /// discovery fetch and no query runs on them, and the sync machine sends what they held again
  /// (`SyncInput.sessionReplaced`). A session whose fetch or query still runs waits: closing it would end the fetch and
  /// cut the discovery short, or end the query's requests there without an answer from a relay that is fine.
  func reroleSessions() async {
    for relay in pendingReroles.sorted()
    where !stopped && !busyDiscoverySessions.contains(relay) && !queryUses(relay) {
      pendingReroles.remove(relay)
      guard machine?.plan.relays.contains(relay) == true, let held = sessions[relay], held != role(of: relay) else {
        continue
      }
      await closeSession(relay)
      _ = await ensureHomeSession(relay, role: role(of: relay))
      await feedSync(.sessionReplaced(relay))
    }
  }

  func holdSessionChecks(with hook: @escaping @Sendable () async -> Void) {
    beforeSessionCheck = hook
  }

  func holdSessionCloses(with hook: @escaping @Sendable () async -> Void) {
    afterSessionClose = hook
  }

  func closeSession(_ relay: RelayURL) async {
    guard sessions.removeValue(forKey: relay) != nil else { return }
    forgetStatus(of: relay)
    discoverySessionClosed(relay)
    querySessionClosed(relay)
    noteSessionClosed(relay)
    indexSessionClosed(relay)
    outboxSessionClosed(relay)
    sideSessionClosed(relay)
    await pool.closeSession(key(relay))
    updateRelay(relay) {
      $0.role = nil
      $0.link = nil
    }
    if let afterSessionClose { await afterSessionClose() }
  }

  /// The machines forget the closed session's status in the same turn, not through the input queue: the start's plan
  /// may be made before a queued input would reach it. The pool sends no status for a session it closes.
  func forgetStatus(of relay: RelayURL) {
    let closed = SyncInput.sessionClosed(relay)
    let commands = machine?.handle(closed, now: now, unixTime: unixNow) ?? []
    let others = side?.machine?.handle(closed, now: now, unixTime: unixNow) ?? []
    assert(commands.isEmpty && others.isEmpty, "a closed session's status sends no command")
  }
}
