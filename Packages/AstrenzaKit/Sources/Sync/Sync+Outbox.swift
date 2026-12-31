import AstrenzaCore
import NostrCrypto
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

/// What the shell keeps for the outbox beside its machine.
struct OutboxWork {
  /// The outbox's work in the shell's input queue. `call`: the call that waits for it.
  enum Item: Sendable {
    case publish(VerifiedEvent, call: Int)
    case wrap(VerifiedEvent, call: Int)
    case retry(EventID, call: Int)
    case discard(EventID, call: Int)
    case broadcast(EventID, [RelayURL], call: Int)
    case check(RequestID)
    case sendAll(call: Int)
    case input(OutboxMachine.Input)
  }

  /// The entries of an earlier run were read from the store.
  var isRestored = false
  /// The `publish`, `retry`, `discard` and `sendOutbox` calls waiting for their turn, by number.
  var calls: [Int: CheckedContinuation<Void, any Error>] = [:]
  /// The `publish` call being carried out: `stop()` leaves it to say itself whether its event was stored.
  var running: Int?
  var lastCall = 0
  /// The account is not shown (`sendOutbox`): the user can be asked nothing. Its calls wait here until all is sent.
  var isUnattended = false
  var senders: [Int] = []
  /// The lookups of relay lists, and the entry each is for.
  var lists = ProfileLookups(kind: RelayLists.relayListKind, prefix: "outbox-lists-")
  var listsFor: [Int: EventID] = [:]
  /// The relays a relay list of the account is still to be sent to, as the pool was told (`updateOwnRelays`).
  var listGoesTo: Set<RelayURL> = []
  var checks = PostChecks()
}

// What the account wrote (decision 0002, "Outbox"): `PublishPlanner` picks the relays and `OutboxMachine` decides what
// is sent when; the shell stores the entries, opens the sessions as queries do, sends on them and feeds back the
// answers. The app signs: no key is known here.
extension Sync {
  /// Takes a signed event of this account. It is stored, so every timeline shows it, before this returns, and sent in
  /// the background from then on, also by later runs, until a relay took it. The people it is for are those its `p`
  /// tags name. `state.outbox` says how it stands.
  ///
  /// A deletion request (kind 5) of an event that is still in the outbox and that no relay can hold is not sent: both
  /// are dropped, and the event leaves the store and every timeline. Of one a relay may hold, nothing more is sent, and
  /// the request goes to the relays that may hold it as well.
  public func publish(_ event: Event) async throws {
    guard event.pubkey == account else { throw PublishError.otherAccount }
    guard let verified = VerifiedEvent(verifying: event) else { throw PublishError.notVerified }
    try await outboxCall { .publish(verified, call: $0) }
  }

  /// Try again: an event no relay took starts over, for another three days.
  public func retry(_ id: EventID) async {
    try? await outboxCall { .retry(id, call: $0) }
  }

  /// Discards an event no relay took: it leaves the outbox, the store and every timeline. One a relay took stays (a
  /// deletion request takes it back).
  public func discard(_ id: EventID) async {
    try? await outboxCall { .discard(id, call: $0) }
  }

  /// A relay others find this author's posts on, for the tags that name one: the first write relay of their stored
  /// relay list. Never one this device merely saw a post on, which would tell others what it reads.
  public func relayHint(for author: PublicKey) -> RelayURL? {
    PublishPlanner.writeRelays(of: author, lists: (try? relayLists(of: [author])) ?? []).first
  }

  /// Queues the call's work and waits until it was done. The queue is handled by a pump of its own: a caller that
  /// started the pump would return only once everything queued behind it was handled as well.
  func outboxCall(_ work: (Int) -> OutboxWork.Item) async throws {
    guard !stopped else { throw PublishError.stopped }
    outboxWork.lastCall += 1
    let number = outboxWork.lastCall
    inbox.append(.outbox(work(number)))
    track { [weak self] in await self?.pump() }
    try await withCheckedThrowingContinuation { outboxWork.calls[number] = $0 }
  }

  func answer(_ call: Int, _ result: Result<Void, PublishError> = .success(())) {
    outboxWork.calls.removeValue(forKey: call)?.resume(with: result.mapError { $0 })
  }

  func wakeOutboxCalls() {
    for call in outboxWork.calls.keys.sorted() where call != outboxWork.running { answer(call, .failure(.stopped)) }
    outboxWork.listsFor = [:]
    for request in outboxWork.checks.open.keys { endCheck(request, isAnswered: false) }
  }

  func perform(_ work: OutboxWork.Item) async {
    switch work {
    case .publish(let event, let call): await publish(event, call: call)
    case .wrap(let wrap, let call): await publish(wrap: wrap, call: call)
    case .retry(let id, let call):
      await restoreOutbox()
      answer(call)
      await feedOutbox(.retry(id))
    case .discard(let id, let call):
      await restoreOutbox()
      if let entry = outbox.entries[id], entry.status != .sent, !entry.isBroadcast {
        // A store that fails keeps the entry: it is still listed, and can be discarded again.
        try? await discard([entry], deletion: localDeletion(of: entry.event))
        if let record = AccountRecord(rawValue: entry.event.kind) { await recordChanged(record) }
        await listChanged(entry.event)
      }
      answer(call)
    case .broadcast(let id, let relays, let call): await broadcast(id, to: relays, call: call)
    case .check(let request): await startCheck(request)
    case .sendAll(let call):
      outboxWork.isUnattended = true
      outboxWork.senders.append(call)
      await restoreOutbox()
      answerSenders()
    case .input(let input): await feedOutbox(input)
    }
  }

  // MARK: - Taking an event

  private func publish(_ event: VerifiedEvent, call: Int) async {
    outboxWork.running = call
    defer { outboxWork.running = nil }
    await restoreOutbox()
    do {
      let left = writeRelays()
      let taken = try await take(event)
      let copies = await copyRecords(after: event.event, leaving: left)
      answer(call)
      for input in [taken].compactMap(\.self) + copies { await feedOutbox(input) }
      if let record = AccountRecord(rawValue: event.event.kind) { await recordChanged(record) }
      await listChanged(event.event)
    } catch {
      answer(call, .failure(error))
    }
  }

  /// Stores the event with its entry, and returns the machine's input for it: nil when nothing is to be sent.
  private func take(_ verified: VerifiedEvent) async throws(PublishError) -> OutboxMachine.Input? {
    let event = verified.event
    guard outbox.entries[event.id] == nil else { return nil }
    let named = event.kind == 5 ? entries(namedBy: event) : []
    // A broadcast was out before: relays this outbox knows nothing of hold it.
    let held = named.filter { $0.isBroadcast || !outbox.holders(of: $0.id).isEmpty }
    let unheld = named.filter { !held.contains($0) }
    do {
      if Self.names(event, only: Set(unheld.map(\.id))) {
        try await discard(unheld, deletion: event)
        return nil
      }
      let entry = try entry(for: event, deleting: held)
      if !unheld.isEmpty { try await discard(unheld, deletion: event) }
      guard !stopped else { throw PublishError.stopped }
      try await writer.store(verified, outbox: entry, dropping: held.map(\.id))
      if !held.isEmpty { await feedOutbox(.dropped(held.map(\.id))) }
      if event.kind == RelayLists.relayListKind { await updateOwnRelays(moving: [entry]) }
      return .added(entry)
    } catch let error as PublishError {
      throw error
    } catch {
      throw .storeFailed("\(error)")
    }
  }

  /// A new entry with its relays; only those known to come first while the relay list of somebody it is for is missing
  /// (the machine asks for the rest). `held`: the entries it deletes that a relay may hold. A relay list needs a write
  /// relay of its own, so the first one can be written.
  private func entry(for event: Event, deleting held: [OutboxEntry]) throws -> OutboxEntry {
    let lists = try relayLists(of: [account] + PublishPlanner.people(of: event))
    let own = event.kind == RelayLists.relayListKind ? [event] : lists
    guard !PublishPlanner.writeRelays(of: account, lists: own).isEmpty else { throw PublishError.noWriteRelays }
    let isPlanned = peopleWithoutList(event, lists: lists).isEmpty
    let holders = held.flatMap { outbox.holders(of: $0.id) } + deliveredHolders(namedBy: event)
    let relays = PublishPlanner.relays(
      for: event, lists: lists, keeping: holders, reachingPeople: isPlanned, indexes: indexRelays,
      takesHints: readRule.mode == .outbox)
    return OutboxEntry(
      event: event, createdAt: unixNow, relays: relays.map { OutboxRelay(relay: $0) }, isPlanned: isPlanned)
  }

  /// The entries of this account a deletion request names.
  private func entries(namedBy deletion: Event) -> [OutboxEntry] {
    deletion.tags(named: "e").compactMap { $0.value.flatMap(EventID.init(hex:)) }.compactMap { outbox.entries[$0] }
  }

  /// Whether a deletion request names these events and nothing else.
  private static func names(_ deletion: Event, only ids: Set<EventID>) -> Bool {
    !ids.isEmpty
      && deletion.tags.filter { $0.name == "e" || $0.name == "a" }
        .allSatisfy { $0.value.flatMap(EventID.init(hex:)).map(ids.contains) ?? false }
  }

  /// Their author deleted these with another client: nothing more of them is sent. The request itself is that client's to
  /// send, and one that names another request changes nothing.
  func outboxReceived(_ events: [Event]) async {
    let gone = events.filter { $0.kind == 5 }.flatMap { deletion in
      entries(namedBy: deletion).filter { $0.event.kind != 5 && $0.event.pubkey == deletion.pubkey }
    }.map(\.id)
    guard !gone.isEmpty else { return }
    for id in gone { try? await writer.removeOutbox(id) }
    await feedOutbox(.dropped(gone))
  }

  private func discard(_ entries: [OutboxEntry], deletion: Event) async throws {
    let ids = entries.map(\.id)
    try await writer.discardOutbox(ids, deletion: deletion)
    await feedOutbox(.dropped(ids))
  }

  /// The deletion that tells the timelines of this device that a discarded event is gone. It carries no signature of its
  /// own, since it is never stored or sent.
  private func localDeletion(of event: Event) -> Event {
    let draft = EventDraft(kind: 5, content: "", tags: [["e", event.id.hex]], createdAt: unixNow)
    return Event(
      id: draft.id(by: event.pubkey), pubkey: event.pubkey, createdAt: draft.createdAt, kind: draft.kind,
      tags: draft.tags, content: draft.content, sig: event.sig)
  }

  // MARK: - The machine

  /// The entries an earlier run left, once per run, before anything else is done with the outbox.
  func restoreOutbox() async {
    guard !outboxWork.isRestored, !stopped, let stored = try? store.outbox(account: account) else { return }
    outboxWork.isRestored = true
    let delivered = (try? store.deliveries(account: account)) ?? []
    state.deliveries = Dictionary(delivered.map { ($0.id, $0) }) { first, _ in first }
    // Without a snapshot nobody told the pool yet, and the account's own relays would be refused their AUTH.
    await updateOwnRelays(moving: stored)
    if !stored.isEmpty { await feedOutbox(.restored(stored)) }
    // The run that took a new relay list may have ended before it got to this.
    await moveOutbox()
  }

  /// Feeds the input, then what its commands found, once all of them ran: before any session closes and before any other
  /// input, or a send without a socket would miss the one that frees.
  func feedOutbox(_ input: OutboxMachine.Input) async {
    var inputs = [input]
    while !stopped, !inputs.isEmpty {
      let commands = outbox.handle(inputs.removeFirst(), now: now, unixTime: unixNow)
      // A command list still running when `stop()` came is dropped there.
      for command in commands where !stopped {
        if let found = await execute(command) { inputs.append(found) }
      }
    }
    guard !stopped else { return }
    state.outbox = outbox.shown.mapValues(OutboxItem.init)
    await ownRelaysFollowOutbox()
    await releaseQuerySessions()
    answerSenders()
  }

  /// Runs the command, and returns what the machine learns from it at once.
  private func execute(_ command: OutboxMachine.Command) async -> OutboxMachine.Input? {
    switch command {
    case .send(let id, let relay): return await send(id, to: relay)
    case .plan(let id): return await plan(id)
    case .withdraw(let id, let relay): await pool.withdraw(id, on: key(relay))
    // A state that could not be written is an older one after a relaunch: a relay is asked again, and answers that it
    // has the event.
    case .save(let entry): try? await writer.saveOutbox(entry)
    case .finished(let entry): await finished(entry)
    case .scheduleTimer(let at): timers.schedule(.outbox, at: at)
    case .cancelTimer: timers.cancel(.outbox)
    }
    return nil
  }

  /// After each input of the sync machine: connections and a path are what the outbox needs to send.
  func outboxFollows(_ input: SyncInput) async {
    let online = keepsConnections && pathAvailable
    if online != outbox.online { await feedOutbox(.online(online)) }
  }

  /// A session's status changed (`state.relays` holds it): the sends on it hear of it.
  func outboxHears(of relay: RelayURL) async {
    guard outbox.busyRelays.contains(relay), let input = standing(of: relay) else { return }
    await feedOutbox(input)
  }

  private func standing(of relay: RelayURL) -> OutboxMachine.Input? {
    guard let diagnostics = state.relays[relay], let link = diagnostics.link else { return nil }
    if let hold = diagnostics.hold, hold.until > now { return .heldBack(relay, hold) }
    return .status(relay, link, asksUser: diagnostics.authQuestionOpen)
  }

  // MARK: - Sending

  /// Sends the event on the relay's session, and returns how the relay stands (nil: not known yet), or that there was
  /// no socket.
  private func send(_ id: EventID, to relay: RelayURL) async -> OutboxMachine.Input? {
    guard outbox.isSending(id, to: relay), let event = outbox.entries[id]?.event else { return nil }
    guard await ensureOutboxSession(relay), await pool.publish(event, to: key(relay)) else {
      return .noSocket(relay, id)
    }
    return standing(of: relay)
  }

  /// The relays the outbox sends to or asks for relay lists: their sessions stay open meanwhile.
  var outboxRelays: Set<RelayURL> {
    outbox.busyRelays.union(outboxWork.lists.relays).union(outboxWork.checks.open.values.map(\.relay))
  }

  /// The relay's open session, whoever opened it, else a new one as a query opens it: within the socket cap, and closed
  /// some time after nothing uses it. Only a few at once, so that queries find a socket; a relay waiting for the user's answer does
  /// not count, or an unanswered question would hold up every other relay.
  private func ensureOutboxSession(_ relay: RelayURL) async -> Bool {
    if sessions[relay] == nil {
      let opened = outbox.busyRelays.filter { queryStreams.sessions.contains($0) && !outbox.asksUser($0) }
      guard opened.count < OutboxMachine.newSessions else { return false }
      if sessions.count >= settings.socketCap, await !takeIdleSocket(for: relay, cap: settings.socketCap) {
        guard await takeLookupSocket(for: relay) else { return false }
      }
    }
    return await ensureSessionWithinCap(relay, for: .writing)
  }

  /// The shell closed the relay's session: the sends there go out again on another one, and a socket is free.
  func outboxSessionClosed(_ relay: RelayURL) {
    for (request, check) in outboxWork.checks.open where check.relay == relay { endCheck(request, isAnswered: false) }
    guard outbox.busyRelays.contains(relay) || outbox.waitsForSocket else { return }
    inbox.append(.outbox(.input(.sessionClosed(relay))))
  }

  // MARK: - The relays of the people an event is for

  /// The time limit of the lookup of relay lists.
  static let listDeadline = Interval.seconds(5)

  /// Asks the index relays once for the relay lists the store lacks, then plans the entry (`planned`); at once when there
  /// is nothing to ask or no relay to ask. "My relays only" asks the account's read relays instead: whose list they do
  /// not have is not reached, and the event goes to the account's write relays alone.
  private func plan(_ id: EventID) async -> OutboxMachine.Input? {
    guard let event = outbox.entries[id]?.event else { return nil }
    let lists = (try? relayLists(of: PublishPlanner.people(of: event))) ?? []
    let missing = peopleWithoutList(event, lists: lists)
    let asked = missing.isEmpty ? [] : listRelays
    let (lookup, requests) = outboxWork.lists.start(asked.map { ($0, missing) })
    outboxWork.listsFor[lookup] = id
    for (relay, spec) in requests {
      var submitted = false
      if !stopped, await ensureQuerySession(relay) { submitted = await pool.submit(spec, to: key(relay)) }
      if !submitted { _ = outboxWork.lists.finished(spec.id) }
    }
    guard !stopped else { return nil }
    guard outboxWork.lists.isRunning(lookup) else { return planned(after: lookup) }
    timers.schedule(.listLookup(lookup), at: now + Self.listDeadline)
    return nil
  }

  func listRequestFinished(_ id: RequestID) async {
    guard let lookup = outboxWork.lists.finished(id) else { return }
    timers.cancel(.listLookup(lookup))
    if let input = planned(after: lookup) { await feedOutbox(input) }
  }

  func listLookupExpired(_ lookup: Int) async {
    for (relay, id) in outboxWork.lists.expire(lookup) { await pool.cancel(id, on: key(relay)) }
    if let input = planned(after: lookup) { await feedOutbox(input) }
  }

  /// What the relays asked sent is stored: the entry gets the relays of everybody it is for. A lookup the background or
  /// a lost path cut short says nothing: the machine asks again once the app is back.
  private func planned(after lookup: Int) -> OutboxMachine.Input? {
    guard let id = outboxWork.listsFor.removeValue(forKey: lookup), let entry = outbox.entries[id], outbox.online
    else { return nil }
    return .planned(id, plannedRelays(of: entry))
  }

  private func peopleWithoutList(_ event: Event, lists: [Event]) -> [PublicKey] {
    let known = Set(lists.map(\.pubkey))
    return PublishPlanner.people(of: event).filter { !known.contains($0) }
  }

  var indexRelays: [RelayURL] { settings.bootstrap.filter(BootstrapRelays.isIndex) }

  /// Where the relay lists of other people are looked for: on the index relays, and with "My relays only" on the
  /// account's read relays.
  var listRelays: [RelayURL] {
    let rule = readRule
    guard rule.mode == .ownRelays else { return indexRelays }
    return Array(rule.readRelays.sorted().prefix(QueryPlanner.ownRelayLimit))
  }

  /// The stored kind 10002 of these people.
  private func relayLists(of people: [PublicKey]) throws -> [Event] {
    try store.events(matching: Filter(authors: people, kinds: [RelayLists.relayListKind]))
  }
}
