import AstrenzaCore
import RelayCore
import RelayPool
import SyncCore

// Timers, and the sessions the shell opened.
extension Sync {
  /// A timer's wake-up, fed only when it is still the pending timer of its key (a stale one is dropped).
  func fired(_ key: TimerKey, token: TimerToken) async {
    guard timers.fire(key, token: token) else { return }
    switch key {
    case .sync(let timer): await feedSync(.timer(timer))
    case .discovery: await feedDiscovery(.timer)
    case .profileLookup(let lookup): await profileLookupExpired(lookup)
    case .authorPage(let fetch): await authorPageExpired(fetch)
    case .authorPageRest(let fetch): await authorPageRestExpired(fetch)
    }
  }

  /// The session of the relay, opened with the role when there is none. False when the pool's session limits refused
  /// it, and after `stop()`.
  func ensureSession(_ relay: RelayURL, role: RelayRole) async -> Bool {
    guard !stopped else { return false }
    if sessions[relay] != nil, await pool.hasSession(key(relay)) { return true }
    let key = await pool.openSession(relay: relay, account: account, role: role)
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

  /// A session for the home sync, which comes before discovery, profiles and queries: when the socket cap refuses it, a
  /// session held for discovery alone gives its socket (an idle one first; taking a busy one cuts the background
  /// discovery short, so its result is not used), else one a profile's page opened for itself (its requests there end
  /// without an answer), else one queries alone use (theirs end as refused).
  func ensureHomeSession(_ relay: RelayURL, role: RelayRole) async -> Bool {
    if await ensureSession(relay, role: role) { return true }
    guard !stopped, sessions.count >= settings.socketCap else { return false }
    let candidates = discoveryOnlySessions.filter { $0 != relay }
    guard
      let victim = candidates.first(where: { !busyDiscoverySessions.contains($0) }) ?? candidates.first
        ?? authorPageOnlySessions.first(where: { $0 != relay }) ?? queryOnlySessions.first(where: { $0 != relay })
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

  /// Sessions a profile's page opened for itself: discovery role, no relay of the home plan, a page uses it and no
  /// query does.
  var authorPageOnlySessions: [RelayURL] {
    let planned = Set(machine?.plan.relays ?? [])
    return sessions.filter {
      $0.value == .discovery && !planned.contains($0.key) && authorPageUses($0.key) && !queryUses($0.key)
    }.keys.sorted()
  }

  /// The sessions a swap left with another role (`pendingReroles`) are opened again with their plan role once no
  /// discovery fetch, no profile's page and no query runs on them, and the sync machine sends what they held again
  /// (`SyncInput.sessionReplaced`). A session whose fetch, page or query still runs waits: closing it would end the
  /// fetch and cut the discovery short, or end the page's or the query's requests there without an answer from a relay
  /// that is fine.
  func reroleSessions() async {
    for relay in pendingReroles.sorted()
    where !stopped && !busyDiscoverySessions.contains(relay) && !authorPageUses(relay) && !queryUses(relay) {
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

  func closeSession(_ relay: RelayURL) async {
    guard sessions.removeValue(forKey: relay) != nil else { return }
    forgetStatus(of: relay)
    discoverySessionClosed(relay)
    await authorPageSessionClosed(relay)
    querySessionClosed(relay)
    await pool.closeSession(key(relay))
    updateRelay(relay) {
      $0.role = nil
      $0.link = nil
    }
  }

  /// The machine forgets the closed session's status in the same turn, not through the input queue: the start's plan
  /// may be made before a queued input would reach it. The pool sends no status for a session it closes.
  private func forgetStatus(of relay: RelayURL) {
    guard var machine else { return }
    let commands = machine.handle(.sessionClosed(relay), now: now, unixTime: unixNow)
    self.machine = machine
    assert(commands.isEmpty, "a closed session's status sends no command")
  }
}
