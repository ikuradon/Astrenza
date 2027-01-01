import AstrenzaCore
import NostrKit
import RelayCore

// The query layer's pagers (decision 0005, section 2; decision 0002, "Query layer"): a query pages, on each relay the
// planner chose, from the top of the newest stretch its coverage lacks down to its floor, with the home sync's pager, page caps, slot rules and AUTH
// stall. Every claim goes through the machine's coverage recorder, under the gap fill's rule: a range that stops part
// way keeps what its pages fetched (`CoverageRecorder.claim`). Retention waits for query ranges as for home ranges, and
// no query range starts while it waits or runs.
extension SyncMachine {
  mutating func queryInput(_ input: QueryInput, _ output: inout [SyncCommand]) {
    switch input {
    case .start(let id, let spec, let lists, let coverage): startQuery(id, spec, lists: lists, coverage, &output)
    case .cancel(let id): cancelQuery(id, &output)
    }
  }

  var queryMutant: CoverageMutant? {
    #if DEBUG
      coverageMutant
    #else
      nil
    #endif
  }

  // MARK: - Start and end

  private mutating func startQuery(
    _ id: QueryID, _ spec: QuerySpec, lists: [Event], _ coverage: ShapeCoverage, _ output: inout [SyncCommand]
  ) {
    guard queries.queries[id] == nil else { return }
    var query = RunningQuery(spec: spec)
    guard pathAvailable, foreground else {
      output.append(.report(.queryEnded(id, .partial([.paused(pathAvailable ? .background : .networkPathDown)]))))
      return
    }
    let extras = queryExtras(spec, lists: lists)
    query.extras = Set(extras)
    let planned = queryPlan(spec, lists: lists)
    if mobileData { query.reasons.append(.mobileData) }
    // An author no planned relay names was never asked: the query cannot be complete for it.
    let routed = Set(planned.flatMap(\.authors))
    if planned.isEmpty || spec.authors.contains(where: { !routed.contains($0) }) { query.reasons.append(.noRelay) }
    query.starting = true
    queries.queries[id] = query
    let asked = withoutRested(planned, spec) + extras.map { ($0, []) }
    // One that claims nothing leaves the stored coverage as it is, to be loaded when it is needed.
    if recordsCoverage(spec) { for (relay, _) in asked { loadStoredFloor(relay, from: coverage) } }
    let ranges = asked.flatMap { relay, authors in
      queryRanges(id, spec, relay: relay, authors: authors, coverage: coverage)
    }
    queries.queries[id]?.answers = RelayAnswers(asked: Set(ranges.map(\.relay)))
    for range in ranges { startQueryRange(range, &output) }
    queries.queries[id]?.starting = false
    finishQueryIfDone(id, &output)
  }

  /// The relays a query started now reads (`QueryPlanner` over the machine's state): the shell loads their stored
  /// coverage for `QueryInput.start` in the same input, so the plan cannot change in between.
  public func queryRelays(_ spec: QuerySpec, lists: [Event]) -> [RelayURL] {
    queryPlan(spec, lists: lists).map(\.relay) + queryExtras(spec, lists: lists)
  }

  /// The relays asked beside the planned ones (`QueryPlanner.extras`).
  private func queryExtras(_ spec: QuerySpec, lists: [Event]) -> [RelayURL] {
    guard spec.relays == nil, !spec.others.isEmpty || !spec.hints.isEmpty else { return [] }
    let input = plannerInput(spec, lists: lists)
    return QueryPlanner.extras(input, beside: QueryPlanner.plan(input).map(\.relay))
  }

  /// The relays a query started now reads, with the authors each is asked for (`QueryPlanner.plan`).
  public func queryPlan(_ spec: QuerySpec, lists: [Event]) -> [(relay: RelayURL, authors: [PublicKey])] {
    if let relays = spec.relays { return relays.map { ($0, spec.authors) } }
    return QueryPlanner.plan(plannerInput(spec, lists: lists))
  }

  private func plannerInput(_ spec: QuerySpec, lists: [Event]) -> QueryPlanner.Input {
    var input = QueryPlanner.Input(
      authors: spec.authors, lists: lists, homeRelays: plan.relaysByAuthor, ownReadRelays: ownReadRelays,
      mode: config.mode, mobileData: mobileData, open: Set(statuses.filter { $0.value.link == .open }.keys),
      unavailable: Set(cannotServe.keys).union(unavailable), asksOwnRelays: spec.asksOwnRelays)
    (input.recipients, input.others, input.hints) = (spec.recipients, spec.others, spec.hints)
    return forOwnLists(input, spec)
  }

  /// A relay the home sync has not loaded yet counts as loaded from the coverage the query was given, which the store
  /// held before this query claimed anything: a newer discovery result that routes the relay later loads it again with
  /// this run's claims in it, which must not move the gap floor (`storedCoverage`, decision 0002). Only the floor takes
  /// it: the query's coverage may predate a retention, and the coverage the machine claims over must not. Before the
  /// start the relay is noted, and the start keeps it loaded with this floor (`QueryPagers.readBeforeStart`).
  private mutating func loadStoredFloor(_ relay: RelayURL, from coverage: ShapeCoverage) {
    guard storedRelays.insert(relay).inserted else { return }
    if account == nil { queries.readBeforeStart.insert(relay) }
    for (shape, ranges) in (coverage.ranges[relay] ?? [:]).sorted(by: { $0.key < $1.key }) {
      for range in ranges {
        storedCoverage.record(
          CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound))
      }
    }
  }

  /// At the start, the floor is the setup's stored coverage, and the relays it was loaded for; the relays queries read
  /// before the start stay loaded, with the floor their coverage gave.
  mutating func loadStoredFloor(_ setup: SyncSetup) {
    let floor = storedCoverage
    storedCoverage = setup.coverage
    storedRelays = Self.relays(setup.routes, setup.ownReadRelays, setup.coverage)
    for relay in queries.readBeforeStart.subtracting(storedRelays).sorted() {
      storedRelays.insert(relay)
      for (author, ranges) in floor.ranges[relay] ?? [:] {
        let shape = Filter(authors: [author], kinds: storedCoverage.kinds).shape
        for range in ranges {
          storedCoverage.record(
            CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound))
        }
      }
    }
    queries.readBeforeStart = []
  }

  /// The relay's ranges of a query: for each author (or the query as a whole without authors) the range from the
  /// query's floor up to the top of the newest stretch of its window that the relay's coverage lacks, the authors
  /// grouped by that top. Not only the newest hole: a range that ends complete claims all of it, and an older hole
  /// left unpaged would let the query report complete over history no page asked for. Covered stretches below the top
  /// are paged again rather than split into ranges, as a resume does. Above `config.resumeGroups` tops the authors
  /// page as one range from the highest top.
  private func queryRanges(
    _ id: QueryID, _ spec: QuerySpec, relay: RelayURL, authors: [PublicKey], coverage: ShapeCoverage
  ) -> [QueryRangePlan] {
    let records = recordsCoverage(spec)
    // Nothing is claimed above now. A lookup claims nothing: its version may come from a device whose clock is ahead.
    let upper = records ? min(spec.until ?? unixNow, unixNow) : spec.until ?? spec.newestSecond(at: unixNow)
    guard spec.since <= upper else { return [] }
    let coverage = records && !spec.asksAgain ? coverage : ShapeCoverage()
    var byTop: [Int64: [PublicKey]] = [:]
    let readers: [PublicKey?] = authors.isEmpty ? [nil] : authors.map(Optional.some)
    for author in readers {
      let shape = spec.filter(authors: author.map { [$0] } ?? []).shape
      let covered = coverage.covered(shape, author: author, on: relay)
      guard let hole = GapReport.subtract(covered, from: spec.since...upper).last else { continue }
      byTop[hole.upperBound, default: []] += author.map { [$0] } ?? []
    }
    var tops = byTop.keys.sorted()
    if tops.count > max(1, config.resumeGroups), let high = tops.last {
      let all = tops.flatMap { byTop[$0] ?? [] }
      tops = [high]
      byTop = [high: all]
    }
    let pageLimit = spec.pageSize ?? (mobileData ? QueryPlanner.mobileDataPageLimit : QueryPlanner.pageLimit)
    return tops.map { top in
      var filter = spec.filter(authors: authors.isEmpty ? [] : byTop[top] ?? [])
      filter.since = spec.since
      return QueryRangePlan(
        query: id, relay: relay, filter: filter, since: spec.since, until: top, pages: spec.pages,
        pageLimit: pageLimit, recordsCoverage: records, passesFullSeconds: spec.asksAgain)
    }
  }

  /// Starts a query range, or holds it while retention waits or runs.
  mutating func startQueryRange(_ plan: QueryRangePlan, restarts: Int = 0, _ output: inout [SyncCommand]) {
    let relay = plan.relay
    guard cannotServe[relay] == nil else {
      noteQueryReason(.stopped(relay, .cannotServe), on: relay, plan.query)
      return
    }
    guard retention == .idle || queryMutant == .retentionIgnoresQueries else {
      queries.held.append(plan)
      return
    }
    let status = statuses[relay]
    var limits = status?.limits ?? EffectiveLimits(information: RelayInformation(), learned: LearnedLimits())
    if queryMutant == .pageLimitOverMaxLimit {
      limits = EffectiveLimits(information: RelayInformation(), learned: LearnedLimits())
    }
    let pager = RangePager(
      relay: relay, filter: plan.filter, until: plan.until, pageLimit: plan.pageLimit, limits: limits,
      learned: status?.learned ?? LearnedLimits(), knownCap: pageCaps.cap(relay: relay, now: now),
      // One piece when the coverage picks the next window: a cut question then always keeps what it fetched, also while
      // a piece without events was not done.
      splitKindClasses: !plan.passesFullSeconds, maxPages: plan.pages)
    queries.nextRange += 1
    var range = QueryRange(id: queries.nextRange, query: plan.query, plan: plan, pager: pager)
    (range.restarts, range.compares) = (restarts, compares(plan))
    queries.ranges[range.id] = range
    if plan.recordsCoverage { output.append(.recordFilterShape(relay, pager.filter.shape)) }
    if status?.authQuestionOpen ?? false {
      // Nothing on this relay can complete while the question is open: stall at once, sending nothing.
      endQueryRange(range.id, .stalled(.auth), &output)
      return
    }
    yieldSlotsToPages(relay, &output)
    queries.ranges[range.id]?.timed = true
    output.append(.scheduleTimer(.query(range.id), at: now + timeLimit(of: plan.query)))
    runQuery(range.id, feeding: .start, &output)
  }

  /// Feeds a query range's pager and carries out what it says.
  mutating func runQuery(_ id: Int, feeding input: RangePager.Input, _ output: inout [SyncCommand]) {
    guard var range = queries.ranges[id] else { return }
    let commands = range.pager.handle(input)
    pageCaps.disprove(relay: range.relay, returned: range.pager.largestPage)
    queries.ranges[id] = range
    carryOut(commands, of: id, &output)
  }

  mutating func carryOut(_ commands: [RangePager.Command], of id: Int, _ output: inout [SyncCommand]) {
    guard let range = queries.ranges[id] else { return }
    for command in commands {
      guard queries.ranges[id] != nil else { return }
      switch command {
      case .fetch(let piece, let filter):
        let request = newRequestID(look.running[range.query] == nil ? "query" : DailyLook.requestKind)
        owners[request] = .query(range: id, piece: piece)
        queries.ranges[id]?.outstanding[request] = piece
        output.append(.submit(range.relay, pageRequest(request, of: range, filter)))
      case .completed(let interval): endQueryRange(id, .completed(interval), &output)
      case .stalled(let reason): endQueryRange(id, .stalled(reason), &output)
      }
    }
  }

  /// A page of a query range ended: the pager takes the relay's current limits, then the page.
  mutating func takeQueryPage(
    _ rangeID: Int, piece: Int, _ events: [Event], _ outcome: RequestOutcome, _ output: inout [SyncCommand]
  ) {
    guard let range = queries.ranges[rangeID] else { return }
    guard !searchAnswered(range, events, outcome, &output) else { return }
    guard !range.compares else { return compared(rangeID, piece: piece, outcome, &output) }
    let relay = range.relay
    var outcome = outcome
    switch queryMutant {
    case .timedOutPageAnswered: outcome = Self.answered(outcome) { $0 == .timedOut }
    case .closedPageAnswered: outcome = Self.answered(outcome) { if case .closed = $0 { true } else { false } }
    case .shortPageCompletes where outcome.allEOSE && events.count < range.plan.pageLimit:
      let whole = CoverageInterval(
        relay: relay, shape: range.pager.filter.shape, since: range.since, until: range.until)
      return endQueryRange(rangeID, .completed(whole), &output)
    default: break
    }
    if queryMutant != .pageLimitOverMaxLimit, let limits = statuses[relay]?.limits {
      runQuery(rangeID, feeding: .limits(limits), &output)
    }
    runQuery(rangeID, feeding: .page(piece: piece, events, outcome), &output)
  }

  /// A mutant's outcome: the chunk ends it picks read as EOSE.
  private static func answered(_ outcome: RequestOutcome, _ picks: (ChunkEnd) -> Bool) -> RequestOutcome {
    RequestOutcome(ends: outcome.ends.map { picks($0) ? .eose(hints: nil) : $0 })
  }

  /// Ends a query range: cancels its outstanding requests, records its proven page cap, records what its end may claim,
  /// and lets waiting work go on.
  mutating func endQueryRange(_ id: Int, _ how: RangeEnd, _ output: inout [SyncCommand]) {
    guard let range = queries.ranges.removeValue(forKey: id) else { return }
    if range.timed { output.append(.cancelTimer(.query(id))) }
    // A search cut short keeps what had come.
    searchFound(range, range.outstanding.keys.flatMap { pageEvents[$0] ?? [] }, &output)
    cancelRequests(of: range, &output)
    if let cap = range.pager.provenCap { pageCaps.record(cap, relay: range.relay, at: now) }
    if case .stalled(.limitsChanged) = how, range.restarts < config.limitsRestarts {
      // The relay's limits changed under the pager: a new pager plans with the new ones.
      startQueryRange(range.plan, restarts: range.restarts + 1, &output)
      startRetentionIfIdle(&output)
      return
    }
    look.used(range.pager.pagesSent, for: range.query)
    if let reason = claimQueryRange(range, how, &output) { noteQueryReason(reason, on: range.relay, range.query) }
    finishQueryIfDone(range.query, &output)
    queryRangeLeft(range.relay, &output)
    startRetentionIfIdle(&output)
  }

  /// A relay asked on the side leaves the query complete when it stops, but not when it has more than it sent.
  private mutating func noteQueryReason(_ reason: QueryPartialReason, on relay: RelayURL, _ id: QueryID) {
    let isCut = if case .cut = reason { true } else { false }
    guard isCut || queries.queries[id]?.extras.contains(relay) == false else { return }
    queries.queries[id]?.reasons.append(reason)
  }

  mutating func cancelRequests(of range: QueryRange, _ output: inout [SyncCommand]) {
    for request in range.outstanding.keys.sorted(by: { $0.description < $1.description }) {
      owners[request] = nil
      pageEvents[request] = nil
      output.append(.cancel(range.relay, request))
    }
  }

  /// The query ends once no range of it pages or waits for retention.
  private mutating func finishQueryIfDone(_ id: QueryID, _ output: inout [SyncCommand]) {
    guard let query = queries.queries[id], !query.starting, queries.ranges(of: id).isEmpty,
      !queries.held.contains(where: { $0.query == id })
    else { return }
    queries.queries[id] = nil
    guard !look.answered(id, query.reasons) else { return }
    output.append(.report(.queryEnded(id, query.reasons.isEmpty ? .complete : .partial(query.reasons))))
  }

  /// The last subscriber left: the requests are cancelled and nothing more is recorded or reported.
  private mutating func cancelQuery(_ id: QueryID, _ output: inout [SyncCommand]) {
    guard queries.queries.removeValue(forKey: id) != nil else { return }
    // A held plan (a restart waiting for retention) may be all that keeps a yielded stream off its relay.
    let heldRelays = Set(queries.held.filter { $0.query == id }.map(\.relay))
    queries.held.removeAll { $0.query == id }
    for rangeID in queries.ranges(of: id) {
      guard let range = queries.ranges.removeValue(forKey: rangeID) else { continue }
      if range.timed { output.append(.cancelTimer(.query(rangeID))) }
      cancelRequests(of: range, &output)
      queryRangeLeft(range.relay, &output)
    }
    for relay in heldRelays.sorted() { queryRangeLeft(relay, &output) }
    startRetentionIfIdle(&output)
  }

  /// A query range left the relay. When it was the last there, a stream that yielded the relay's slots goes out again
  /// with a new follow-up budget, as after a discovery fetch (`slotWanted`): counted against the resume's, a few
  /// queries on a one-slot relay would use it up and leave the seconds the stream was away a home gap row.
  private mutating func queryRangeLeft(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    if queries.ranges(on: relay).isEmpty, relays[relay]?.liveWanted == true { relays[relay]?.followUps = 0 }
    liveAfterRanges(relay, &output)
  }

  // MARK: - What the relays and the app do

  /// A query range's time limit came: it stops with what it fetched.
  mutating func queryTimeLimit(_ id: Int, _ output: inout [SyncCommand]) {
    guard let range = queries.ranges[id] else { return }
    guard !range.compares else { return askPlainly(id, &output) }
    endQueryRange(id, .stopped(.timeLimit), &output)
  }

  /// Events of a query page; those the store did not write cut what its range may claim.
  mutating func queryReceived(_ rangeID: Int, _ id: RequestID, _ events: [Event], unstored: Set<EventID>) {
    guard queries.ranges[rangeID] != nil else { return }
    pageEvents[id, default: []] += events
    markQueryUnstored(rangeID, events.filter { unstored.contains($0.id) })
  }

  /// Notes events of a query range the store did not write (those inside its window).
  mutating func markQueryUnstored(_ rangeID: Int, _ events: [Event]) {
    guard let range = queries.ranges[rangeID] else { return }
    let inside = events.filter { (range.since...range.until).contains($0.createdAt) }
    guard let newest = inside.map(\.createdAt).max() else { return }
    queries.ranges[rangeID]?.unstored += inside.map(\.id)
    queries.ranges[rangeID]?.unstoredNewest = max(range.unstoredNewest ?? newest, newest)
  }

  /// A relay's session changed: an AUTH question that opened stalls its query ranges, as it does home ranges.
  mutating func queryStatusChanged(
    _ relay: RelayURL, old: RelayStatus?, _ status: RelayStatus, _ output: inout [SyncCommand]
  ) {
    guard status.authQuestionOpen, !(old?.authQuestionOpen ?? false) else { return }
    for id in queries.ranges(on: relay) { runQuery(id, feeding: .authPending, &output) }
  }

  /// Every query range of the relay ends as `stop` (a relay that cannot serve the account, a pause).
  mutating func stopQueryRanges(_ stop: RangeStop, on relay: RelayURL? = nil, _ output: inout [SyncCommand]) {
    for plan in queries.held where relay == nil || plan.relay == relay {
      noteQueryReason(.stopped(plan.relay, stop), on: plan.relay, plan.query)
    }
    let droppedPlans = queries.held.filter { relay == nil || $0.relay == relay }
    queries.held.removeAll { relay == nil || $0.relay == relay }
    for query in Set(droppedPlans.map(\.query)).sorted() { finishQueryIfDone(query, &output) }
    let ids = relay.map { queries.ranges(on: $0) } ?? queries.ranges.keys.sorted()
    for id in ids { endQueryRange(id, .stopped(stop), &output) }
    for relay in Set(droppedPlans.map(\.relay)).sorted() { queryRangeLeft(relay, &output) }
  }

  /// The relay's session was replaced: each query range there pages again from its start on the new session (held
  /// while retention waits, which may then run).
  mutating func restartQueryRanges(on relay: RelayURL, _ output: inout [SyncCommand]) {
    for id in queries.ranges(on: relay) {
      guard let range = queries.ranges.removeValue(forKey: id) else { continue }
      if range.timed { output.append(.cancelTimer(.query(id))) }
      cancelRequests(of: range, &output)
      startQueryRange(range.plan, restarts: range.restarts, &output)
    }
    startRetentionIfIdle(&output)
  }

  /// Query ranges held for retention start once it finished. Each query they belong to is `starting` meanwhile: a
  /// range that ends at once (an AUTH question opened while it was held) must not end its query while the query's
  /// other plans are still to start, which would leave them paging for a query that no longer exists.
  mutating func startHeldQueryRanges(_ output: inout [SyncCommand]) {
    let waiting = queries.held
    queries.held = []
    let affected = Set(waiting.map(\.query)).sorted()
    for query in affected { queries.queries[query]?.starting = true }
    for plan in waiting {
      guard queries.queries[plan.query] != nil else {
        queryRangeLeft(plan.relay, &output)
        continue
      }
      startQueryRange(plan, &output)
    }
    for query in affected {
      queries.queries[query]?.starting = false
      finishQueryIfDone(query, &output)
    }
  }
}
