import AstrenzaCore
import RelayCore
import SyncCore

/// The sessions opened for a question or a post that nobody uses now. The next quote of the same screen asks the same
/// relay again, and a new connection for each one is what relays count (decision 0002, "Query layer").
struct IdleSessions {
  static let stay: Interval = .seconds(30)

  /// Since when each of them has not been used.
  var since: [RelayURL: Instant] = [:]
  /// When the next one is to close.
  var closesAt: Instant?
}

extension Sync {
  /// After each input and each by-id wave: the discovery-role sessions that queries, lookups, the outbox or the timeline
  /// in Home's place used and none uses now close after a while, on any network, and at once in the background and above
  /// the socket cap. Not where the home plan reads, nor while discovery runs (it closes its own when it finishes).
  ///
  /// A re-role that waited for a query or a lookup runs once none uses the relay. Each call looks at what is used now,
  /// not at what left since the last call: a relay used and left between two calls would keep its re-role waiting for
  /// good.
  func releaseQuerySessions() async {
    var closing: [RelayURL] = []
    var next: Instant?
    let before = queryStreams.idle.since
    for relay in queryStreams.sessions.sorted() {
      guard sessions[relay] == .discovery, !(machine?.plan.relays.contains(relay) ?? false) else {
        queryStreams.sessions.remove(relay)
        queryStreams.idle.since[relay] = nil
        continue
      }
      guard !isInUse(relay) else {
        queryStreams.idle.since[relay] = nil
        continue
      }
      let end = idleEnd(relay)
      if end <= now { closing.append(relay) } else { next = min(next ?? end, end) }
    }
    if !discoveryRunning { await closeIdle(closing) }
    guard !stopped else { return }
    if outbox.waitsForSocket, queryStreams.idle.since.contains(where: { before[$0.key] == nil }) {
      inbox.append(.outbox(.input(.socketFree)))
    }
    scheduleIdleClose(next)
    if pendingReroles.contains(where: { !queryUses($0) }) { await reroleSessions() }
  }

  /// These, and the ones unused for longest above the socket cap.
  private func closeIdle(_ over: [RelayURL]) async {
    let surplus = max(0, sessions.count - over.count - socketCap)
    let closing = over + idleSessions.filter { !over.contains($0) }.prefix(surplus)
    for relay in closing where !stopped && !isInUse(relay) { await closeSession(relay) }
  }

  private func scheduleIdleClose(_ next: Instant?) {
    guard next != queryStreams.idle.closesAt else { return }
    queryStreams.idle.closesAt = next
    if let next { timers.schedule(.idleSessions, at: next) } else { timers.cancel(.idleSessions) }
  }

  func idleSessionsExpired() async {
    queryStreams.idle.closesAt = nil
    await releaseQuerySessions()
  }

  /// The socket cap is full and `relay` needs a session: the one not used for longest gives its socket, whoever asks.
  @discardableResult
  func takeIdleSocket(for relay: RelayURL, cap: Int? = nil) async -> Bool {
    guard !stopped, sessions[relay] == nil, sessions.count >= cap ?? socketCap, let victim = idleSessions.first else {
      return false
    }
    await closeSession(victim)
    return true
  }

  /// Whether a query, a lookup, the outbox or the timeline in Home's place uses the relay's session now.
  private func isInUse(_ relay: RelayURL) -> Bool { queryUses(relay) || sideRelays.contains(relay) }

  /// Those not used for longest first.
  private var idleSessions: [RelayURL] {
    queryStreams.idle.since.filter { relay, _ in
      sessions[relay] == .discovery && !isInUse(relay) && !profileLookups.relays.contains(relay)
        && !busyDiscoverySessions.contains(relay) && !(machine?.plan.relays.contains(relay) ?? false)
    }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.map(\.key)
  }

  /// When the session closes: at once when its connection is not open, or the pool would connect again for nobody.
  /// Names are asked for wherever a session is open, which holds none open by itself, and an index relay's stays for a
  /// question that is known and near.
  private func idleEnd(_ relay: RelayURL) -> Instant {
    guard keepsConnections, state.relays[relay]?.link == .open else { return now }
    if profileLookups.relays.contains(relay) { queryStreams.idle.since[relay] = now }
    var since = queryStreams.idle.since[relay] ?? now
    queryStreams.idle.since[relay] = since
    if BootstrapRelays.isIndex(relay), let question = nearIndexQuestion { since = max(since, question) }
    return since + IdleSessions.stay
  }
}
