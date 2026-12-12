import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import SyncCore

// A profile's pages of one author's posts (decision 0002, "Profiles"): `AuthorPages` decides the relays and judges the
// answers; the shell opens the sessions, submits the requests and returns when the page ended. What the relays send
// goes through the pool's verification into the store, and from there to the lists like every stored event. Nothing
// is written to coverage.
extension Sync {
  /// Fetches a page of `author`'s posts older than `until` (inclusive; the newest page with its lists when `nil`) and
  /// returns how it ended for display once its rounds ended (`AuthorPages`: every request ended, the grace after the
  /// first answer or the deadline passed). Requests a grace cut short run on, holding their sessions, until their
  /// deadline: the result then names the page (`rest`) and `authorPageRest` gives its final result. Returns at once
  /// after `stop()` and without a network path.
  public func fetchAuthorPage(_ author: PublicKey, until: Int64?) async -> AuthorPages.Result {
    guard !stopped else { return AuthorPages.Result() }
    guard pathAvailable else { return AuthorPages.Result(offline: true) }
    let mobileData = state.mobileData
    let limit = mobileData ? AuthorPages.mobileDataRelayLimit : AuthorPages.relayLimit
    let listsBefore = storedLists(of: author)
    let relays = AuthorPages.relays(
      for: author, lists: listsBefore,
      fallbacks: [machine?.plan.relaysByAuthor[author] ?? [], discoveryResult?.ownReadRelays ?? []],
      open: Set(sessions.keys), limit: limit)
    // Only relays whose session opened are asked: one the socket cap refuses ends nothing and claims nothing.
    let opened = await openAuthorSessions(relays)
    let (fetch, requests) = authorPages.start(
      author: author, until: until, limit: mobileData ? AuthorPages.mobileDataPageLimit : AuthorPages.pageLimit,
      relays: opened, maxLimits: await maxLimits(opened))
    authorPageRelays[fetch] = opened
    await runAuthorRound(fetch, requests)
    if until == nil, !stopped, pathAvailable, let page = authorPages.fetches[fetch] {
      // The newest page brought the author's kind 10002: its write relays not asked yet are asked once more.
      let writeBefore = AuthorPages.writeRelays(of: author, lists: listsBefore)
      let writeAfter = AuthorPages.writeRelays(of: author, lists: storedLists(of: author))
      if writeAfter != writeBefore {
        let new = writeAfter.filter { !page.asked.contains($0) }.prefix(limit)
        let opened = await openAuthorSessions(Array(new))
        authorPageRelays[fetch, default: []] += opened
        await runAuthorRound(fetch, authorPages.followUp(fetch, relays: opened, maxLimits: await maxLimits(opened)))
      }
    }
    var result = authorPages.end(fetch) ?? AuthorPages.Result()
    result.offline = !pathAvailable
    if result.rest == nil {
      await enqueue(.authorPageEnded(authorPageRelays.removeValue(forKey: fetch) ?? []))
    } else if let deadline = authorPages.lateDeadline(fetch) {
      timers.schedule(.authorPageRest(fetch), at: deadline)
    }
    return result
  }

  /// The final result of a page whose display result named it (`AuthorPages.Result.rest`): what every request of it
  /// brought once those a grace cut short ended, at their deadline at the latest. `nil` after `stop()` and for a page
  /// not known (also one asked for twice).
  public func authorPageRest(_ fetch: Int) async -> AuthorPages.Result? {
    if let result = authorRests.removeValue(forKey: fetch) { return result }
    guard !stopped, authorPages.fetches[fetch] != nil, authorRestWaiters[fetch] == nil else { return nil }
    await withCheckedContinuation { authorRestWaiters[fetch] = $0 }
    return authorRests.removeValue(forKey: fetch)
  }

  /// A page's late requests ended: its final result waits for `authorPageRest` (a few are kept: the caller may have
  /// gone), and its sessions are released.
  private func endAuthorRest(_ fetch: Int) async {
    guard let result = authorPages.endRest(fetch) else { return }
    timers.cancel(.authorPageRest(fetch))
    authorRests[fetch] = result
    while authorRests.count > 16, let oldest = authorRests.keys.min() { authorRests[oldest] = nil }
    authorRestWaiters.removeValue(forKey: fetch)?.resume()
    await enqueue(.authorPageEnded(authorPageRelays.removeValue(forKey: fetch) ?? []))
  }

  /// Opens a session for each relay that has none, with the discovery role (the socket cap, not the relay budget),
  /// and holds every opened one for the page: the relays whose session is open, in order.
  private func openAuthorSessions(_ relays: [RelayURL]) async -> [RelayURL] {
    var opened: [RelayURL] = []
    for relay in relays where !stopped {
      guard await ensureSession(relay, role: sessions[relay] ?? .discovery) else { continue }
      authorSessionUsers[relay, default: 0] += 1
      opened.append(relay)
    }
    return opened
  }

  /// The `max_limit` each relay's session plans with now. One the relay's NIP-11 document brings after this lowers the
  /// request's limit in the pool: its full answer then counts as fewer events than the limit, which claims nothing.
  private func maxLimits(_ relays: [RelayURL]) async -> [RelayURL: Int] {
    var limits: [RelayURL: Int] = [:]
    for relay in relays { limits[relay] = await pool.limits(key(relay))?.maxLimit }
    return limits
  }

  /// Submits a round's requests and waits until it ended.
  private func runAuthorRound(_ fetch: Int, _ requests: [(relay: RelayURL, spec: RequestSpec)]) async {
    for (relay, spec) in requests {
      // A session that went away meanwhile (a replan, `stop()`) takes no request: it ends without an answer.
      var submitted = false
      if !stopped, sessions[relay] != nil { submitted = await pool.submit(spec, to: key(relay)) }
      if !submitted { _ = authorPages.finished(spec.id, answered: false) }
    }
    if !stopped, let end = authorPages.waits(fetch, from: now) {
      timers.schedule(.authorPage(fetch), at: end)
      await withCheckedContinuation { authorWaiters[fetch] = $0 }
    }
  }

  /// A page's sessions it no longer uses close unless something else keeps them: the home plan reads the relay, its
  /// role is no longer discovery's, discovery runs (it closes its own when it finishes) or another page uses it. Runs
  /// as work of the input queue (`Work.authorPageEnded`), never beside it: the re-roles feed the sync machine, and a
  /// page ends in the caller's task, outside the queue.
  func releaseAuthorSessions(_ relays: [RelayURL]) async {
    for relay in relays {
      let users = (authorSessionUsers[relay] ?? 1) - 1
      authorSessionUsers[relay] = users > 0 ? users : nil
      guard users <= 0, !stopped, sessions[relay] == .discovery, !discoveryRuns,
        !(machine?.plan.relays.contains(relay) ?? false)
      else { continue }
      await closeSession(relay)
    }
    // A swap's new role waited for the pages on the relay.
    if !pendingReroles.isEmpty { await reroleSessions() }
  }

  private var discoveryRuns: Bool {
    guard let phase = discovery?.phase else { return false }
    return phase != .idle && phase != .done
  }

  /// Events of a page's request: counted for its claim unless the store failed to write them.
  func authorPageReceived(_ id: RequestID, _ events: [Event]) {
    authorPages.received(id, events.filter { !unstored.contains($0.id) })
  }

  /// The relay's session closed under page requests (a replan dropped the relay, the home sync took the socket): the
  /// pool ends nothing it held, so each ends here without an answer, and its page goes on without waiting for its
  /// deadline.
  func authorPageSessionClosed(_ relay: RelayURL) async {
    for id in authorPages.requests(on: relay) { await authorRequestFinished(id, answered: false) }
  }

  /// A page's request ended, however it ended.
  func authorRequestFinished(_ id: RequestID, answered: Bool) async {
    let page = authorPages.fetch(of: id)
    guard let fetch = authorPages.finished(id, answered: answered) else {
      if answered, let (fetch, end) = authorPages.answered(id, at: now) { timers.schedule(.authorPage(fetch), at: end) }
      if let page { await endAuthorRest(page) }
      return
    }
    timers.cancel(.authorPage(fetch))
    authorWaiters.removeValue(forKey: fetch)?.resume()
  }

  /// The network path went away: every round running and every late request ends now, as at its deadline (a request
  /// queued on a socket that cannot open would not end otherwise).
  func endAuthorRoundsOffline() async {
    for fetch in authorPages.fetches.keys.sorted() {
      timers.cancel(.authorPage(fetch))
      let waiter = authorWaiters.removeValue(forKey: fetch)
      let ending = authorPages.expire(fetch, at: now) + authorPages.expireLate(fetch, at: nil)
      for (relay, id) in ending { await pool.cancel(id, on: key(relay)) }
      waiter?.resume()
      await endAuthorRest(fetch)
    }
  }

  /// A page's round reached its end (the grace after its first answer, or its deadline): its requests whose deadline
  /// came are cancelled, the others run on as late requests, and the round ends.
  func authorPageExpired(_ fetch: Int) async {
    let waiter = authorWaiters.removeValue(forKey: fetch)
    for (relay, id) in authorPages.expire(fetch, at: now) { await pool.cancel(id, on: key(relay)) }
    waiter?.resume()
  }

  /// A page's late request reached its deadline: it is cancelled, and the page ends when it was the last.
  func authorPageRestExpired(_ fetch: Int) async {
    for (relay, id) in authorPages.expireLate(fetch, at: now) { await pool.cancel(id, on: key(relay)) }
    if let next = authorPages.lateDeadline(fetch) {
      timers.schedule(.authorPageRest(fetch), at: next)
    } else {
      await endAuthorRest(fetch)
    }
  }

  func wakeAuthorWaiters() {
    let waiters = authorWaiters
    let restWaiters = authorRestWaiters
    (authorWaiters, authorRestWaiters, authorRests) = ([:], [:], [:])
    for fetch in authorPages.fetches.keys {
      timers.cancel(.authorPage(fetch))
      timers.cancel(.authorPageRest(fetch))
    }
    authorPages = AuthorPages()
    authorSessionUsers = [:]
    authorPageRelays = [:]
    for fetch in waiters.keys.sorted() { waiters[fetch]?.resume() }
    for fetch in restWaiters.keys.sorted() { restWaiters[fetch]?.resume() }
  }

  /// Whether a page holds the relay's session (discovery leaves it open when it finishes).
  func authorPageUses(_ relay: RelayURL) -> Bool { authorSessionUsers[relay] != nil }

  private func storedLists(of author: PublicKey) -> [Event] {
    (try? store.events(
      matching: Filter(authors: [author], kinds: [RelayLists.contactListKind, RelayLists.relayListKind])))
      ?? []
  }
}
