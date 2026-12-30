import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import SyncCore

// The resolvers' kind 0 lookups (decision 0002, "Resolvers"): `ProfileLookups` decides the relays; the shell submits
// the requests on sessions that are open already and returns when every request ended. What the relays send goes
// through the pool's verification into the store, and from there to the timeline like every stored event.
extension Sync {
  /// Looks up the newest kind 0 of `authors` and returns, once it ended, whose stored kind 0 is a profile, and of whom a
  /// relay answered that it has none. Returns at once after `stop()`, or when no open relay can be asked.
  ///
  /// Who has none after it is looked for on the index relays when their turn comes (`Sync+Indexes`), and shows then as
  /// every stored profile does. For an opened profile, whose own relays were asked before, that is all there is to do:
  /// it goes out at once, for the relay list too, and the call returns when it ended.
  public func lookUpProfiles(_ authors: [PublicKey], for place: IndexLookups.Place) async -> ProfileLookupResult {
    guard !stopped, !authors.isEmpty else { return ProfileLookupResult() }
    if place == .opened {
      wantFromIndexes(authors, kinds: [0, RelayLists.relayListKind], for: .opened)
      await waitForIndexes(authors)
      return ProfileLookupResult(found: storedProfiles(of: authors))
    }
    let result = await lookUpWhereRead(authors)
    wantFromIndexes(authors.filter { !result.found.contains($0) }, kinds: [0], for: place)
    return result
  }

  public func lookUpProfiles(_ authors: [PublicKey]) async -> ProfileLookupResult {
    await lookUpProfiles(authors, for: .screen)
  }

  private func lookUpWhereRead(_ authors: [PublicKey]) async -> ProfileLookupResult {
    let assignment = ProfileLookups.assign(
      authors, plan: machine?.plan, ownReadRelays: discoveryResult?.ownReadRelays ?? [], open: Set(sessions.keys))
    let (lookup, requests) = profileLookups.start(assignment)
    for (relay, spec) in requests {
      // A session that went away meanwhile (a replan, `stop()`) takes no request: it ends without an answer.
      var submitted = false
      if !stopped, sessions[relay] != nil { submitted = await pool.submit(spec, to: key(relay)) }
      if !submitted { _ = profileLookups.finished(spec.id) }
    }
    if profileLookups.isRunning(lookup), !stopped {
      timers.schedule(.profileLookup(lookup), at: now + ProfileLookups.deadline)
      await withCheckedContinuation { profileWaiters[lookup] = $0 }
    }
    let found = storedProfiles(of: authors)
    let answered = profileLookups.takeAnswered(lookup)
    return ProfileLookupResult(found: found, notFound: answered.subtracting(found), answered: answered)
  }

  /// A lookup request ended, however it ended.
  func profileRequestFinished(_ id: RequestID, outcome: RequestOutcome) {
    guard let lookup = profileLookups.finished(id, answered: outcome.allEOSE) else { return }
    timers.cancel(.profileLookup(lookup))
    profileWaiters.removeValue(forKey: lookup)?.resume()
  }

  /// A lookup reached its deadline: its requests still running are cancelled, and it ends.
  func profileLookupExpired(_ lookup: Int) async {
    let waiter = profileWaiters.removeValue(forKey: lookup)
    for (relay, id) in profileLookups.expire(lookup) { await pool.cancel(id, on: key(relay)) }
    waiter?.resume()
  }

  func wakeProfileWaiters() {
    let waiters = profileWaiters
    profileWaiters = [:]
    for lookup in profileLookups.running.keys { timers.cancel(.profileLookup(lookup)) }
    profileLookups = ProfileLookups()
    for waiter in waiters.values { waiter.resume() }
  }

  /// The authors whose stored kind 0 is a profile: one that is not gives the rows nothing to show.
  func storedProfiles(of authors: [PublicKey]) -> Set<PublicKey> {
    guard let stored = try? store.events(matching: Filter(authors: authors, kinds: [0])) else { return [] }
    return Set(stored.filter { ProfileMetadata(event: $0) != nil }.map(\.pubkey))
  }
}
