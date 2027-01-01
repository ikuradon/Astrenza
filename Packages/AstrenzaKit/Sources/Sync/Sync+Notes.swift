import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import SyncCore

/// A by-id lookup's work in the shell's input queue.
enum NoteWork: Sendable {
  /// A new lookup's first wave.
  case start(Int)
  /// A lookup request ended outside the pool's output (its session closed under it): not answered.
  case unanswered(RequestID)
}

/// Tests: which read of a by-id lookup's notes from the store is next.
enum NoteRead: Sendable {
  /// The caller's notes, before any lookup starts.
  case start
  /// The lookup's notes, before its next wave is planned or it ends.
  case wave
  /// The caller's notes, after the lookups it waited for ended.
  case end
}

// The resolvers' by-id reads of quoted and reposted notes (decision 0002, "Resolvers", by-id reads): `NoteLookups`
// and `IdPlanner` decide; the shell reads the hints' `event_seen` rows and relay lists, opens sessions as queries do,
// submits the requests, ends each wave at its deadline, and reads back which notes the store holds. The requests never
// reach the sync machine: nothing is paged, and no filter shape or coverage is recorded.
extension Sync {
  /// Looks up the notes by id, with the hints the referencing events give (relays, author, the referencing events
  /// themselves), and returns how each ended: found (the store holds it at the end), not found (every relay asked
  /// answered without it), or failed (a store that failed to write or read it included). A note the store holds is
  /// found at once; a note a running lookup asks for waits for that lookup. Returns at once after `stop()`, with every
  /// note the store does not hold failed. `tapped`: the user tapped the card's load button, which runs the full plan in
  /// mobile data mode too (R7: a tap allows what the mode holds back). A waiting caller's hints are not added to the
  /// running lookup: it asks where its own caller's hints point.
  ///
  /// An article is asked for by its address the same way. One asked for by the id of a version the store does not keep,
  /// because it holds a newer one, is found, and that one goes to the timelines (`tellNewer`).
  public func lookUpNotes(
    _ ids: [PostName], hints: [PostName: NoteHints], tapped: Bool = false
  ) async -> NoteLookupResult {
    let first = await lookUpNotesOnce(ids, hints: hints, tapped: tapped)
    guard tapped, !stopped, !first.restricted.isEmpty else { return first.result }
    // A tap whose note a mobile data lookup was already asking for waited for it: that lookup asked only the open
    // sessions, so the notes it did not find are asked again with the full plan, now that nothing asks for them.
    let again = await lookUpNotesOnce(first.restricted, hints: hints, tapped: true).result
    var result = first.result
    for id in first.restricted {
      result.notFound.remove(id)
      result.failed.remove(id)
    }
    result.found.formUnion(again.found)
    result.notFound.formUnion(again.notFound)
    result.failed.formUnion(again.failed)
    return result
  }

  /// One pass of `lookUpNotes`, and the notes it left unfound that it waited for from a lookup restricted by mobile
  /// data mode.
  private func lookUpNotesOnce(
    _ ids: [PostName], hints: [PostName: NoteHints], tapped: Bool
  ) async -> (result: NoteLookupResult, restricted: [PostName]) {
    var unique: Set<PostName> = []
    let ids = ids.filter { unique.insert($0).inserted }
    let stored = storedNotes(ids, .start) ?? []
    guard !stopped, !ids.isEmpty else { return (Self.noteResult(ids, stored: stored, ended: NoteLookupResult()), []) }
    let missing = ids.filter { !stored.contains($0) }
    let joinedRestricted = missing.filter { id in
      noteLookups.lookup(asking: id).map { noteLookups.mobileData(of: $0) } ?? false
    }
    // Every lookup this call reads is counted before the first await, so none ends unread in between.
    var waited = Set(missing.compactMap { noteLookups.lookup(asking: $0) })
    let new = missing.filter { noteLookups.lookup(asking: $0) == nil }
    var started: Int?
    if !new.isEmpty {
      let mobileData = !tapped && (machine?.mobileData ?? state.mobileData)
      let lookup = noteLookups.start(new, hints: hints, mobileData: mobileData)
      waited.insert(lookup)
      started = lookup
    }
    for lookup in waited { noteReaders[lookup, default: 0] += 1 }
    if let started { queueStart(started) }
    var ended = NoteLookupResult()
    for lookup in waited.sorted() {
      let result = await noteResult(of: lookup)
      ended.notFound.formUnion(result.notFound)
      ended.failed.formUnion(result.failed)
      ended.found.formUnion(result.found)
    }
    // A read that fails knows of no note: each one fails.
    guard let held = storedNotes(ids, .end) else {
      return (Self.noteResult(ids, stored: [], ended: NoteLookupResult()), [])
    }
    let result = Self.noteResult(ids, stored: held, ended: ended)
    return (result, joinedRestricted.filter { !result.found.contains($0) })
  }

  /// A new lookup's first wave goes out as the input queue's work, as every later wave does: sent from the call, it
  /// could open a session in the socket that work in the queue freed for itself while it waits on the pool, such as
  /// the one the home sync takes at the socket cap. A pump of its own handles it, as a query's join (`queueJoin`).
  private func queueStart(_ lookup: Int) {
    inbox.append(.notes(.start(lookup)))
    track { [weak self] in await self?.pump() }
  }

  /// The result for the caller's notes: found when the store holds it now, else as its lookup ended, else failed.
  private static func noteResult(
    _ ids: [PostName], stored: Set<PostName>, ended: NoteLookupResult
  ) -> NoteLookupResult {
    var result = NoteLookupResult()
    for id in ids {
      if stored.contains(id) || ended.found.contains(id) {
        result.found.insert(id)
      } else if ended.notFound.contains(id) {
        result.notFound.insert(id)
      } else {
        result.failed.insert(id)
      }
    }
    return result
  }

  /// Waits for a lookup's end and reads it; the last reader forgets it.
  private func noteResult(of lookup: Int) async -> NoteLookupResult {
    if noteResults[lookup] == nil, noteLookups.isRunning(lookup), !stopped {
      await withCheckedContinuation { noteWaiters[lookup, default: []].append($0) }
    }
    let result = noteResults[lookup] ?? NoteLookupResult()
    let readers = (noteReaders[lookup] ?? 1) - 1
    if readers > 0 {
      noteReaders[lookup] = readers
    } else {
      noteReaders[lookup] = nil
      noteResults[lookup] = nil
    }
    return result
  }

  /// Starts the lookup's next wave once no wave of it runs, or ends it. A wave none of whose requests could be sent
  /// ends at once, and the next one is planned.
  func advanceNotes(_ lookup: Int) async {
    while !stopped, noteLookups.isRunning(lookup), !noteLookups.waveRunning(lookup) {
      timers.cancel(.noteLookup(lookup))
      let found = storedNotes(noteLookups.ids(of: lookup), .wave)
      if found == nil { noteLookups.storeUnread(lookup) }
      let mobileData = noteLookups.mobileData(of: lookup)
      let context = noteContext(noteLookups.hints(of: lookup), mobileData: mobileData)
      let asked = noteLookups.asked(by: lookup)
      let answered = noteLookups.answered(by: lookup)
      let held = (found ?? []).union(noteLookups.replaced(in: lookup))
      switch noteLookups.nextWave(lookup, found: held, context: context) {
      case .ended(var result):
        let embedded = takeEmbedded(answered.filter { !result.found.contains($0.key) })
        result.find(embedded.map { .id($0.id) })
        // Before the first await: whoever waits for the lookup reads its result from then on.
        noteLookupEnded(lookup, result)
        await writer.tell(embedded)
        // Asking only connections that are open, a list would lead nowhere.
        if !mobileData { wantLists(for: asked.filter { !result.found.contains($0.key) }) }
      case .requests(let requests):
        timers.schedule(.noteLookup(lookup), at: now + NoteLookups.deadline)
        for request in requests { await submitNote(request) }
      }
    }
    if !stopped { await releaseQuerySessions() }
  }

  /// A request on the relay's session, else on a new one within the socket cap: a request without a session ends
  /// unanswered.
  private func submitNote(_ request: NoteRequest) async {
    var submitted = false
    if !stopped, await ensureSessionWithinCap(request.relay) {
      #if DEBUG
        if noteLookupMutant == .recordsShape { recordNoteShapes(request) }
      #endif
      submitted = await pool.submit(request.spec, to: key(request.relay))
    }
    if !submitted { _ = noteLookups.finished(request.spec.id, answered: false) }
  }

  /// A lookup request ended: answered only when every chunk ended with EOSE.
  func noteRequestFinished(_ id: RequestID, outcome: RequestOutcome) async {
    guard let lookup = noteLookups.finished(id, answered: outcome.allEOSE) else { return }
    await advanceNotes(lookup)
  }

  func perform(_ work: NoteWork) async {
    switch work {
    case .start(let lookup):
      await advanceNotes(lookup)
    case .unanswered(let id):
      guard let lookup = noteLookups.finished(id, answered: false) else { return }
      await advanceNotes(lookup)
    }
  }

  /// A wave reached its deadline: its requests still running are cancelled, and the next wave is planned.
  func noteLookupExpired(_ lookup: Int) async {
    for (relay, id) in noteLookups.expire(lookup) { await pool.cancel(id, on: key(relay)) }
    await advanceNotes(lookup)
  }

  /// The relay's session closed under lookup requests: the pool ends nothing it held, so each ends here unanswered,
  /// after the work running now.
  func noteSessionClosed(_ relay: RelayURL) {
    for id in noteLookups.requests(on: relay) { inbox.append(.notes(.unanswered(id))) }
  }

  private func noteLookupEnded(_ lookup: Int, _ result: NoteLookupResult) {
    timers.cancel(.noteLookup(lookup))
    if noteReaders[lookup] != nil { noteResults[lookup] = result }
    for waiter in noteWaiters.removeValue(forKey: lookup) ?? [] { waiter.resume() }
  }

  func wakeNoteWaiters() {
    for lookup in noteLookups.running { timers.cancel(.noteLookup(lookup)) }
    noteLookups.removeAll()
    let waiters = noteWaiters
    noteWaiters = [:]
    for waiter in waiters.keys.sorted().flatMap({ waiters[$0] ?? [] }) { waiter.resume() }
  }

  func watchNoteReads(with hook: @escaping @Sendable (NoteRead) -> Void) {
    beforeNoteRead = hook
  }

  /// A lookup request's events reached the shell: the asked notes among those the store did not write count as not
  /// answered.
  func noteEventsReceived(_ events: [Event], id: RequestID) async {
    await tellNewer(than: events, id: id)
    noteLookups.unstored(events.filter { unstored.contains($0.id) }, by: id)
  }

  /// The notes the store holds; nil when the read failed.
  private func storedNotes(_ names: [PostName], _ read: NoteRead) -> Set<PostName>? {
    guard !names.isEmpty else { return [] }
    beforeNoteRead?(read)
    guard let stored = try? store.posts(named: names) else { return nil }
    return Set(stored.map { .id($0.id) } + stored.compactMap(\.articleAddress).map(PostName.address))
      .intersection(names)
  }

  /// Of an article asked for by its id a relay may send an old version, which the store does not keep beside a newer
  /// one. The timelines get both, the newer one first: only the old one says which article its id stands for.
  private func tellNewer(than events: [Event], id: RequestID) async {
    for event in events {
      guard let address = event.articleAddress, let newest = try? store.post(named: .address(address)),
        newest.id != event.id, noteLookups.replaced(event.id, by: id)
      else { continue }
      await writer.tell([newest, event])
    }
  }

  // MARK: - Again

  /// Looks for the relay lists of the authors of notes nobody had, when they are not stored.
  private func wantLists(for notes: [PostName: NotesAgain.Note]) {
    let authors = Set(notes.values.compactMap(\.hints.author))
    guard !authors.isEmpty else { return }
    let listed = Set(storedLists(of: Array(authors), legacy: false).map(\.pubkey))
    wantFromIndexes(authors.subtracting(listed).sorted(), kinds: [RelayLists.relayListKind], for: .screen)
    let waiting = notes.filter { note in
      note.value.hints.author.map { !listed.contains($0) && indexes.lookups.looksFor([$0]) } ?? false
    }
    indexes.notes.wait(for: waiting)
  }

  /// People were asked about on the index relays: the notes that waited for the list of one are asked for once more. What
  /// comes reaches their cards from the store. Whom no answer spoke of is asked about again, and their notes wait on.
  func askForNotesAgain(by people: Set<PublicKey>) {
    let listed = Set(storedLists(of: Array(people), legacy: false).map(\.pubkey))
    let people = people.filter { listed.contains($0) || !indexes.lookups.looksFor([$0]) }
    let notes = indexes.notes.asked(about: people, listed: listed)
    guard !stopped, !notes.isEmpty else { return }
    let mobileData = machine?.mobileData ?? state.mobileData
    queueStart(
      noteLookups.start(
        notes.keys.sorted(), hints: notes.mapValues(\.hints), mobileData: mobileData, asked: notes.mapValues(\.asked)))
  }

  /// What the planner reads now: the relays that sent each referencing event (`event_seen`, sorted) and who wrote it, the
  /// stored relay lists of these writers and of the authors the hints name, the home plan, the own read and bootstrap
  /// relays, the mode, the sessions and the relays not to ask. A store read that fails gives nothing, which only asks
  /// fewer relays. `mobileData`: the lookup's, set when it started.
  private func noteContext(_ hints: [NoteHints], mobileData: Bool) -> IdPlanner.Context {
    var seen: [EventID: [RelayURL]] = [:]
    let referencing = Set(hints.flatMap(\.referencing)).sorted()
    for id in referencing {
      seen[id] = ((try? store.relays(seen: id)) ?? []).sorted()
    }
    let events = referencing.isEmpty ? [] : (try? store.events(matching: Filter(ids: referencing))) ?? []
    let referrers = events.reduce(into: [:]) { $0[$1.id] = $1.pubkey }
    let authors = Set(hints.compactMap(\.author)).union(referrers.values).sorted()
    let lists =
      authors.isEmpty
      ? []
      : (try? store.events(
        matching: Filter(authors: authors, kinds: [RelayLists.contactListKind, RelayLists.relayListKind]))) ?? []
    return IdPlanner.Context(
      seen: seen, referrers: referrers, lists: lists, homeRelays: machine?.plan.relaysByAuthor ?? [:],
      ownReadRelays: discoveryResult?.ownReadRelays ?? [], bootstrap: settings.bootstrap,
      mode: machine?.config.mode ?? (settings.mode == .outbox ? .outbox : .ownRelays),
      mobileData: mobileData,
      open: Set(sessions.keys),
      unavailable: Set((machine?.cannotServe ?? [:]).keys).union(machine?.unavailable ?? []),
      asksNamed: settings.asksNamedRelays)
  }
}

#if DEBUG
  /// A broken by-id rule a test switches on: it must make a test fail.
  enum NoteLookupMutant: Hashable, Sendable {
    /// A lookup request records its filter shapes when sent and a completed interval when answered, as a page does.
    case recordsShape
  }

  extension Sync {
    func setNoteLookupMutant(_ mutant: NoteLookupMutant?) {
      noteLookupMutant = mutant
    }

    /// The mutant: the request's filter shapes, and a completed interval over all time for each, as if a page claimed
    /// them.
    fileprivate func recordNoteShapes(_ request: NoteRequest) {
      for filter in request.spec.filters {
        recordCoverage { try store.recordFilterShape(filter.shape, relay: request.relay, account: account) }
        let interval = CoverageInterval(relay: request.relay, shape: filter.shape, since: 0, until: unixNow)
        recordCoverage { try store.recordCompleted(interval, account: account) }
      }
    }
  }
#endif
