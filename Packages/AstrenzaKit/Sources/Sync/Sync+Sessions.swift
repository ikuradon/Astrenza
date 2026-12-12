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

  func holdSessionChecks(with hook: @escaping @Sendable () async -> Void) {
    beforeSessionCheck = hook
  }

  func closeSession(_ relay: RelayURL) async {
    guard sessions.removeValue(forKey: relay) != nil else { return }
    await pool.closeSession(key(relay))
    updateRelay(relay) {
      $0.role = nil
      $0.link = nil
    }
  }
}
