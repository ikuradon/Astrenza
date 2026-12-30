import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

/// What a query stream (`Sync.query`) sends, in this order: the local result once, then the matching events of each
/// batch the store writes, with the fetch's end among them after every batch written before it.
public enum QueryUpdate: Hashable, Sendable {
  /// What the store held for the query when the stream started (none for a search: no stored event matches one).
  case local([Event])
  /// The events of a batch the store wrote that match the query. A batch written while the local result was read may
  /// repeat events of it.
  case stored([Event])
  /// A search: what one relay found, in its order, all of it stored by now. Also what the store held before, which
  /// `.stored` never says.
  case found([Event])
  /// A relay answered a page of it, whether it had something or not; what it sent was stored before. With all relays
  /// that sent their last one so far.
  case answered(RelayAnswers)
  /// The fetch ended: complete, or partial with its reasons. The stream goes on with `.stored` until the caller stops
  /// reading it, since a bounded list still takes what the store writes later.
  case ended(QueryEnd)
}

/// A query stream's work in the shell's input queue.
enum QueryWork: Sendable {
  /// The stream's local result went out: it waits for the running fetch of its spec, or starts one.
  case joined(Int, QuerySpec)
  /// The stream terminated.
  case left(Int)
}

/// The query streams of the shell: which running fetch each stream waits for, the streams of each fetch, and the
/// requests and sessions of the fetches.
struct QueryStreams {
  /// Streams that have not terminated.
  var alive: Set<Int> = []
  var lastStream = 0
  var lastQuery = 0
  /// The running fetches, with their spec and the streams waiting for their end.
  var running: [QueryID: (spec: QuerySpec, streams: Set<Int>)] = [:]
  /// Query requests sent and not ended, with their relay and number of filters.
  var requests: [RequestID: (relay: RelayURL, filters: Int)] = [:]
  /// Discovery-role sessions a query used: closed once no query uses them (`Sync.releaseQuerySessions`).
  var sessions: Set<RelayURL> = []

  /// The running fetch of a spec: identical running specs share one.
  func fetch(of spec: QuerySpec) -> QueryID? {
    running.first { $0.value.spec == spec }?.key
  }

  mutating func start(_ spec: QuerySpec, stream: Int) -> QueryID {
    lastQuery += 1
    let id = QueryID(lastQuery)
    running[id] = (spec, [stream])
    return id
  }

  /// A stream left: the fetch to cancel when it was the last one waiting for it.
  mutating func leave(_ stream: Int) -> QueryID? {
    alive.remove(stream)
    guard let id = running.first(where: { $0.value.streams.contains(stream) })?.key else { return nil }
    running[id]?.streams.remove(stream)
    guard running[id]?.streams.isEmpty == true else { return nil }
    running[id] = nil
    return id
  }

  /// A fetch ended: the streams that waited for it.
  mutating func end(_ id: QueryID) -> [Int] {
    (running.removeValue(forKey: id)?.streams ?? []).sorted()
  }
}

// The query layer's shell (decision 0005, section 2; decision 0002, "Sync shell"): the streams, sharing, and the
// sessions of the relays queries read beside the home plan.
extension Sync {
  /// Reads `spec` from the store at once and fetches what its relays' coverage lacks (`SyncMachine` pages it beside
  /// the home sync). The stream sends `.local`, then the matching batches the store writes, with the fetch's `.ended`
  /// among them. `readsLocal` false: no store read and no `.local`, for a caller that reads the store its own way (a
  /// profile reads its window with the posts' context). An identical spec whose fetch runs shares it; when the last
  /// stream waiting for a fetch terminates, its requests are cancelled. Works before the home sync starts. After
  /// `stop()` the stream ends at once, and `stop()` ends every stream.
  public func query(_ spec: QuerySpec, readsLocal: Bool = true) async -> AsyncStream<QueryUpdate> {
    let (stream, continuation) = AsyncStream.makeStream(of: QueryUpdate.self)
    guard !stopped else {
      continuation.finish()
      return stream
    }
    queryStreams.lastStream += 1
    let number = queryStreams.lastStream
    queryStreams.alive.insert(number)
    continuation.onTermination = { [weak self] _ in Task { await self?.queryStreamEnded(number) } }
    let filter = Self.storedFilter(spec)
    await writer.addQueryFeed(number, matching: filter, continuation)
    if let beforeQueryRead { await beforeQueryRead() }
    guard !stopped, queryStreams.alive.contains(number) else {
      await writer.removeQueryFeed(number)
      continuation.finish()
      return stream
    }
    // A store that cannot be read gives an empty local result; the fetch and the stored batches still come.
    if readsLocal { continuation.yield(.local(filter.map { (try? store.events(matching: $0)) ?? [] } ?? [])) }
    await writer.releaseQueryFeed(number)
    queueJoin(number, spec)
    return stream
  }

  /// Queued in this turn, ahead of the stream's `.left`, but handled by a pump of its own: a caller that started the
  /// pump would get the stream only once the whole queue was handled. A `stop()` during the stream's last await comes
  /// before this: the pump then handles nothing and only wakes the `drain()` callers.
  func queueJoin(_ number: Int, _ spec: QuerySpec) {
    inbox.append(.query(.joined(number, spec)))
    track { [weak self] in await self?.pump() }
  }

  /// What the store reads and announces for a spec: its filter over its window. A search has none.
  static func storedFilter(_ spec: QuerySpec) -> Filter? {
    guard spec.search == nil else { return nil }
    return Filter(
      authors: spec.authors.isEmpty ? nil : spec.authors, kinds: spec.kinds, tagValues: spec.tags,
      since: spec.since, until: spec.until)
  }

  private func queryStreamEnded(_ number: Int) async {
    guard queryStreams.alive.remove(number) != nil else { return }
    await enqueue(.query(.left(number)))
  }

  func perform(_ work: QueryWork) async {
    switch work {
    case .joined(let number, let spec): await joinQuery(number, spec)
    case .left(let number): await leaveQuery(number)
    }
  }

  /// A stream waits for the running fetch of its spec, or starts one: its relays' stored lists and coverage are read in
  /// this input, so the plan the machine makes is the one they were read for.
  func joinQuery(_ number: Int, _ spec: QuerySpec) async {
    guard queryStreams.alive.contains(number), let machine else { return }
    let spec = allowed(spec)
    if let id = queryStreams.fetch(of: spec) {
      queryStreams.running[id]?.streams.insert(number)
      return
    }
    let id = queryStreams.start(spec, stream: number)
    let lists = storedLists(of: spec.authors + spec.recipients) + storedLists(of: spec.others, legacy: false)
    let coverage = loadShapeCoverage(machine.queryRelays(spec, lists: lists))
    await feedSync(.query(.start(id, spec, lists: lists, coverage: coverage)))
  }

  /// A stream terminated: it no longer gets updates, and the last stream of a fetch cancels it.
  func leaveQuery(_ number: Int) async {
    await writer.removeQueryFeed(number)
    guard let id = queryStreams.leave(number) else { return }
    await feedSync(.query(.cancel(id)))
  }

  /// What a relay found for a search, to the streams that wait for it: the store took nothing in that has ended.
  func queryFound(_ id: QueryID, _ found: [Event]) async {
    let events = found.filter { !$0.hasEnded(at: unixNow) }
    for number in (queryStreams.running[id]?.streams ?? []).sorted() { await writer.sendFound(events, to: number) }
  }

  func queryAnswered(_ id: QueryID, _ answers: RelayAnswers) async {
    for number in (queryStreams.running[id]?.streams ?? []).sorted() { await writer.sendAnswered(answers, to: number) }
  }

  /// The machine ended a fetch: each stream that waited for it gets its end after the batches stored before it.
  func queryEnded(_ id: QueryID, _ end: QueryEnd) async {
    for number in queryStreams.end(id) { await writer.endQueryFeed(number, end) }
  }

  /// Where `spec` is covered now, within its window, read from the store: for each author the ranges every relay the
  /// planner picks for it covers, the authors' ranges intersected; for a query without authors, its relays' ranges.
  /// Not Home's rule (any relay): a relay that holds few of an author's posts covers all of its time at once, and what
  /// another still pages would count as read. A relay with no coverage of the author does not count (it never answered),
  /// nor one in `leavingOut`, unless that leaves none; without a network path any relay's coverage counts, since the
  /// rest cannot be asked for. Every recorded shape that implies the query counts, the home sync's too. A search and a
  /// spec that records no coverage have none. The planner reads the machine's state now, as a query started now would.
  public func queryCoverage(_ spec: QuerySpec, leavingOut: Set<RelayURL> = []) -> [ClosedRange<Int64>] {
    let spec = allowed(spec)
    guard let machine, spec.search == nil, spec.recordsCoverage, spec.since <= spec.until ?? .max else { return [] }
    let plan = machine.queryPlan(spec, lists: storedLists(of: spec.authors + spec.recipients))
    let coverage = loadShapeCoverage(plan.map(\.relay))
    let window = spec.since...(spec.until ?? .max)
    let readers: [PublicKey?] = spec.authors.isEmpty ? [nil] : spec.authors.map(Optional.some)
    var result: [ClosedRange<Int64>]?
    for author in readers {
      let shape = Filter(authors: author.map { [$0] }, kinds: spec.kinds, tagValues: spec.tags).shape
      let relays = plan.filter { entry in author.map { entry.authors.contains($0) } ?? true }.map(\.relay)
      let claims = relays.map { (relay: $0, ranges: coverage.covered(shape, author: author, on: $0)) }
        .filter { !$0.ranges.isEmpty }
      let answered = claims.filter { !leavingOut.contains($0.relay) }
      let counted = (answered.isEmpty ? claims : answered).map(\.ranges)
      let covered =
        machine.pathAvailable
        ? counted.dropFirst().reduce(counted.first ?? [], Self.intersect)
        : ClosedRange.merged(claims.flatMap(\.ranges))
      result = result.map { Self.intersect($0, covered) } ?? covered
    }
    return Self.intersect(result ?? [], [window])
  }

  /// The seconds both lists of merged ranges hold.
  static func intersect(_ lhs: [ClosedRange<Int64>], _ rhs: [ClosedRange<Int64>]) -> [ClosedRange<Int64>] {
    guard let low = lhs.first?.lowerBound, let high = lhs.last?.upperBound else { return [] }
    return GapReport.subtract(rhs, from: low...high).reduce(lhs) { ClosedRange.cutting($1, from: $0) }
  }

  /// The stored coverage of the relays a query reads, every shape, relay by relay: a relay whose coverage cannot be
  /// read starts with none, which only fetches more, and is noted.
  func loadShapeCoverage(_ relays: [RelayURL]) -> ShapeCoverage {
    var coverage = ShapeCoverage()
    for relay in Set(relays).sorted() {
      do {
        let loaded = try ShapeCoverage.load(from: store, account: account, relays: [relay])
        for (shape, ranges) in loaded.ranges[relay] ?? [:] {
          for range in ranges {
            coverage.record(
              CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound))
          }
        }
      } catch {
        note(.coverageStoreFailed("\(relay): \(error)"))
      }
    }
    return coverage
  }

  /// The stored kind 3 and kind 10002 of these people, for the query planner's routes. `legacy` false: without kind 3,
  /// which is long, for people of whom there can be many.
  func storedLists(of authors: [PublicKey], legacy: Bool = true) -> [Event] {
    guard !authors.isEmpty else { return [] }
    let kinds = (legacy ? [RelayLists.contactListKind] : []) + [RelayLists.relayListKind]
    return (try? store.events(matching: Filter(authors: authors, kinds: kinds))) ?? []
  }

  // MARK: - Sessions

  /// The relays the query layer pages on or waits to page on, the relays by-id lookups ask now, those the outbox
  /// sends to or asks, and the index relays asked about people.
  func queryUses(_ relay: RelayURL) -> Bool {
    (machine?.queries.relays.contains(relay) ?? false) || noteLookups.relays.contains(relay)
      || outboxRelays.contains(relay) || indexes.lookups.held.contains(relay) || indexes.lookups.busy.contains(relay)
  }

  /// The relays queries, by-id lookups, the outbox and the timeline in Home's place use.
  var usedBesideIndexes: Set<RelayURL> {
    (machine?.queries.relays ?? []).union(noteLookups.relays).union(outboxRelays).union(sideRelays)
  }

  /// A session for a query's request: the relay's open one, else a new one with the discovery role (the socket cap,
  /// not the relay budget) when the cap has room, else one whose socket a by-id lookup gives (`takeLookupSocket`). A
  /// query takes no other socket: the home plan comes first (decision 0005, "Priority"), and discovery runs for the
  /// screen in use as well.
  func ensureQuerySession(_ relay: RelayURL, for use: SessionUse = .posts) async -> Bool {
    if await ensureSessionWithinCap(relay, for: use) { return true }
    guard mayOpen(relay, for: use), await takeLookupSocket(for: relay) else { return false }
    return await ensureSessionWithinCap(relay, for: use)
  }

  /// The relay's open session, else a new one with the discovery role when the socket cap has room; held for queries
  /// and lookups. A by-id lookup's request uses this alone: a lookup takes no socket from another user, since discovery
  /// and queries keep priority.
  func ensureSessionWithinCap(_ relay: RelayURL, for use: SessionUse = .posts) async -> Bool {
    let role = sessions[relay] ?? .discovery
    if mayOpen(relay, for: use) { await giveIndexSocket(to: relay) }
    guard await ensureSession(relay, role: role, for: use) else { return false }
    if sessions[relay] == .discovery { queryStreams.sessions.insert(relay) }
    return true
  }

  /// The socket cap is full and `relay` needs a session for a query or a discovery fetch: a session by-id lookups alone
  /// use closes, and the lookups' requests there end unanswered (their notes fail and are asked again later). False
  /// when the cap has room (the refusal was another) or no such session is left.
  func takeLookupSocket(for relay: RelayURL) async -> Bool {
    guard !stopped, sessions.count >= socketCap,
      let victim = lookupOnlySessions.first(where: { $0 != relay })
    else { return false }
    await closeSession(victim)
    return true
  }

  /// Sessions held for by-id lookups, or questions about people, alone: no query pages or waits there, and the outbox does not send there.
  var lookupOnlySessions: [RelayURL] {
    let asked = noteLookups.relays.union(indexes.lookups.held).union(indexes.lookups.busy)
    return queryOnlySessions.filter { relay in
      asked.contains(relay) && !(machine?.queries.relays.contains(relay) ?? false)
        && !outboxRelays.contains(relay) && !sideUses(relay)
    }
  }

  /// After each input and each by-id wave: the discovery-role sessions queries, lookups or the timeline in Home's place
  /// used that none uses now
  /// close, unless the home plan reads the relay or discovery runs (it closes its own when it finishes). A re-role that
  /// waited for a query or a lookup runs once none uses the relay. Each call looks at what is used now, not at what
  /// left since the last call: a relay used and left between two calls would keep its re-role waiting for good.
  func releaseQuerySessions() async {
    let used = usedBesideIndexes.union(indexes.lookups.held).union(indexes.lookups.busy)
    for relay in queryStreams.sessions.subtracting(used).sorted() where !stopped {
      queryStreams.sessions.remove(relay)
      guard sessions[relay] == .discovery, !(machine?.plan.relays.contains(relay) ?? false), !discoveryRunning else {
        continue
      }
      await closeSession(relay)
    }
    if !stopped, pendingReroles.contains(where: { !queryUses($0) }) { await reroleSessions() }
  }

  /// Sessions held for queries, or the timeline in Home's place, alone: the last the home sync takes a socket from.
  var queryOnlySessions: [RelayURL] {
    queryStreams.sessions.filter { relay in
      sessions[relay] == .discovery && !(machine?.plan.relays.contains(relay) ?? false)
        && !busyDiscoverySessions.contains(relay)
    }.sorted()
  }

  /// The relay's session closed under query requests: the pool ends nothing it held, so each ends here as refused, as
  /// one sent without a session does, after the work running now.
  func querySessionClosed(_ relay: RelayURL) {
    queryStreams.sessions.remove(relay)
    let ended = queryStreams.requests.filter { $0.value.relay == relay }.sorted { $0.key.raw < $1.key.raw }
    for (id, request) in ended {
      queryStreams.requests[id] = nil
      let outcome = RequestOutcome(ends: (0..<request.filters).map { _ in .refused("no session: session closed") })
      inbox.append(.sync(.finished(relay, id, outcome)))
    }
  }

  func holdQueryReads(with hook: @escaping @Sendable () async -> Void) {
    beforeQueryRead = hook
  }
}

extension RequestID {
  /// The sync machine numbers its query pages `sync-query-n` (`SyncMachine.newRequestID`).
  var isQuery: Bool { raw.hasPrefix("sync-query-") }
}
