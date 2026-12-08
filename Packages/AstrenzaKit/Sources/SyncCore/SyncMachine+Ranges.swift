import AstrenzaCore
import NostrKit
import RelayCore

/// How a range ended.
enum RangeEnd: Hashable, Sendable {
  case completed(CoverageInterval)
  case stalled(PagerStall)
  case stopped(RangeStop)
}

// Resumes, gap fills and the pagers under them.
extension SyncMachine {
  // MARK: - Resume

  mutating func resumeAll(_ output: inout [SyncCommand]) {
    guard pathAvailable else {
      output.append(.report(.paused(.networkPathDown)))
      return
    }
    guard foreground else {
      output.append(.report(.paused(.background)))
      return
    }
    let order = OutboxPlanner.burstOrder(plan, budget: config.budget.resume)
    let resuming = Set(ranges.values.filter { $0.purpose == .resume }.map(\.relay))
    queueResume(order.filter { !resuming.contains($0) }, &output)
  }

  /// Queues relays for a resume and starts as many as the resume budget allows.
  mutating func queueResume(_ relays: [RelayURL], _ output: inout [SyncCommand]) {
    for relay in relays where !resumeQueue.contains(relay) { resumeQueue.append(relay) }
    pumpResume(&output)
  }

  /// Starts queued resumes while fewer than `budget.resume` relays are resuming.
  mutating func pumpResume(_ output: inout [SyncCommand]) {
    while canPage, !resumeQueue.isEmpty,
      Set(ranges.values.filter { $0.purpose == .resume }.map(\.relay)).count < max(1, config.budget.resume)
    {
      let relay = resumeQueue.removeFirst()
      startResume(relay, &output)
    }
  }

  /// The relay's newest page down to its previous coverage (or the initial window), and its live stream.
  private mutating func startResume(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard let state = relays[relay], !state.authors.isEmpty else { return }
    submitLive(relay, &output)
    let until = unixNow
    let previous = coverage.upper(of: state.authors, on: relay).map { min($0, until) }
    let since = min(previous ?? windowStart, until)
    startRange(RangePlan(relay: relay, purpose: .resume, authors: state.authors, since: since, until: until), &output)
  }

  // MARK: - Gap fill

  /// Pages the range on every relay of the plan for the authors it has not completed there (UX-3: loaded on demand).
  /// The window ends at now at the latest: nothing after now can have been fetched.
  mutating func fillGap(_ requested: ClosedRange<Int64>, _ output: inout [SyncCommand]) {
    guard pathAvailable, foreground else {
      output.append(.report(.paused(pathAvailable ? .background : .networkPathDown)))
      return
    }
    guard requested.lowerBound <= unixNow else { return }
    let window = requested.lowerBound...min(requested.upperBound, unixNow)
    for relay in plan.relays {
      let authors = (relays[relay]?.authors ?? []).filter { author in
        !GapReport.subtract(coverage.covered(author, on: relay), from: window).isEmpty
      }
      guard !authors.isEmpty else { continue }
      startRange(
        RangePlan(relay: relay, purpose: .gap, authors: authors, since: window.lowerBound, until: window.upperBound),
        &output)
    }
  }

  // MARK: - Ranges

  /// Starts a pager for the authors on the relay, or holds it while retention waits or runs.
  mutating func startRange(_ plan: RangePlan, restarts: Int = 0, _ output: inout [SyncCommand]) {
    let relay = plan.relay
    guard cannotServe[relay] == nil else { return }
    guard retention == .idle else {
      if !held.contains(plan) { held.append(plan) }
      return
    }
    let status = statuses[relay]
    let limits = status?.limits ?? EffectiveLimits(information: RelayInformation(), learned: LearnedLimits())
    let filter = Filter(authors: plan.authors, kinds: config.kinds, since: plan.since)
    let pager = RangePager(
      relay: relay, filter: filter, until: plan.until, pageLimit: config.pageLimit, limits: limits,
      learned: status?.learned ?? LearnedLimits(), knownCap: pageCaps.cap(relay: relay, now: now),
      splitKindClasses: true, maxPages: plan.purpose == .resume ? config.resumePages : config.gapPages)
    nextRange += 1
    var range = SyncRange(
      id: nextRange, relay: relay, purpose: plan.purpose, authors: plan.authors, since: plan.since, until: plan.until,
      pager: pager)
    range.restarts = restarts
    ranges[range.id] = range
    output.append(.recordFilterShape(relay, pager.filter.shape))
    if status?.authQuestionOpen ?? false {
      // Nothing on this relay can complete while the question is open: stall at once, sending nothing.
      end(range.id, .stalled(.auth), &output)
      return
    }
    run(range.id, feeding: .start, &output)
  }

  /// Drops ranges held for retention that match, reporting each as stopped (a paused app or a dropped relay must not
  /// page when retention finishes).
  mutating func dropHeld(_ stop: RangeStop, _ output: inout [SyncCommand], where matches: (RangePlan) -> Bool) {
    for plan in held where matches(plan) {
      output.append(.report(.rangeStopped(plan.relay, plan.since...plan.until, stop)))
      if plan.purpose == .resume { output.append(.report(.resumed(plan.relay, .incomplete(stop)))) }
    }
    held.removeAll(where: matches)
  }

  /// Feeds the range's pager and carries out what it says.
  mutating func run(_ id: Int, feeding input: RangePager.Input, _ output: inout [SyncCommand]) {
    guard var range = ranges[id] else { return }
    let commands = range.pager.handle(input)
    pageCaps.disprove(relay: range.relay, returned: range.pager.largestPage)
    ranges[id] = range
    for command in commands {
      guard ranges[id] != nil else { return }
      switch command {
      case .fetch(let piece, let filter):
        let request = newRequestID("page")
        owners[request] = .page(range: id, piece: piece)
        ranges[id]?.outstanding[request] = piece
        output.append(.submit(range.relay, RequestSpec(id: request, mode: .fetch, filters: [filter])))
      case .completed(let interval): end(id, .completed(interval), &output)
      case .stalled(let reason): end(id, .stalled(reason), &output)
      }
    }
  }

  /// Ends a range: cancels its outstanding page requests (also those held for AUTH), records its proven page cap once,
  /// records or reports what it showed, and lets waiting work go on.
  mutating func end(_ id: Int, _ how: RangeEnd, _ output: inout [SyncCommand]) {
    guard let range = ranges.removeValue(forKey: id) else { return }
    for request in range.outstanding.keys.sorted(by: { $0.description < $1.description }) {
      owners[request] = nil
      pageEvents[request] = nil
      output.append(.cancel(range.relay, request))
    }
    if let cap = range.pager.provenCap {
      // A pager's proof counts once, when it stops (`ObservedPageCaps`).
      pageCaps.record(cap, relay: range.relay, at: now)
    }
    switch how {
    case .completed(let interval): completed(range, interval, &output)
    case .stalled(.limitsChanged) where range.restarts < config.limitsRestarts:
      // The relay's limits changed under the pager: a new pager plans with the new ones.
      startRange(
        RangePlan(
          relay: range.relay, purpose: range.purpose, authors: range.authors, since: range.since, until: range.until),
        restarts: range.restarts + 1, &output)
    case .stalled(let reason): stopped(range, .stalled(reason), &output)
    case .stopped(let stop): stopped(range, stop, &output)
    }
    if range.purpose == .resume { pumpResume(&output) }
    startRetentionIfIdle(&output)
  }

  /// Records the completed interval, cut above the newest event that was not stored.
  private mutating func completed(_ range: SyncRange, _ interval: CoverageInterval, _ output: inout [SyncCommand]) {
    var kept: CoverageInterval? = interval
    if let newest = range.unstoredNewest, newest >= interval.since {
      kept =
        newest < interval.until
        ? CoverageInterval(relay: interval.relay, shape: interval.shape, since: newest + 1, until: interval.until) : nil
      output.append(.report(.coverageCut(interval, kept: kept, unstored: range.unstored)))
    }
    if let kept { output.append(.recordCompleted(kept)) }
    guard range.purpose == .resume else { return }
    if let kept, kept.since == interval.since {
      output.append(.report(.resumed(range.relay, .complete)))
    } else {
      output.append(
        .report(.resumed(range.relay, .gap(interval.since...(kept.map { $0.since - 1 } ?? interval.until)))))
    }
  }

  private mutating func stopped(_ range: SyncRange, _ stop: RangeStop, _ output: inout [SyncCommand]) {
    output.append(.report(.rangeStopped(range.relay, range.since...range.until, stop)))
    guard range.purpose == .resume else { return }
    if stop == .stalled(.pageBudget) {
      // More than the newest page: the rest down to the previous coverage is a gap. The safe boundary is the newest of
      // the pieces' oldest events, so no piece's unfetched events are left above it.
      let oldest = range.pager.pieces.compactMap(\.oldest).max() ?? range.until
      output.append(.report(.resumed(range.relay, .gap(range.since...max(range.since, oldest)))))
    } else {
      output.append(.report(.resumed(range.relay, .incomplete(stop))))
    }
  }

  // MARK: - Arrivals

  mutating func received(_ id: RequestID, _ events: [Event], unstored: [EventID], _ output: inout [SyncCommand]) {
    switch owners[id] {
    case .page(let rangeID, _) where ranges[rangeID] != nil:
      pageEvents[id, default: []] += events
      let missing = Set(unstored)
      markUnstored(rangeID, events.filter { missing.contains($0.id) })
    case .live(let relay) where !unstored.isEmpty:
      // A live event the store did not write may lie inside a range still paging on this relay, which must then not
      // record coverage over it.
      output.append(.report(.liveUnstored(relay, unstored)))
      let missing = events.filter { Set(unstored).contains($0.id) }
      for rangeID in ranges.keys.sorted() where ranges[rangeID]?.relay == relay {
        markUnstored(rangeID, missing)
      }
    default: return
    }
  }

  /// Notes events of the range the store did not write (those inside its window): its coverage stops above them.
  private mutating func markUnstored(_ rangeID: Int, _ events: [Event]) {
    guard let range = ranges[rangeID] else { return }
    let inside = events.filter { (range.since...range.until).contains($0.createdAt) }
    guard let newest = inside.map(\.createdAt).max() else { return }
    ranges[rangeID]?.unstored += inside.map(\.id)
    ranges[rangeID]?.unstoredNewest = max(range.unstoredNewest ?? newest, newest)
  }

  mutating func finished(_ relay: RelayURL, _ id: RequestID, _ outcome: RequestOutcome, _ output: inout [SyncCommand]) {
    switch owners.removeValue(forKey: id) {
    case .live(let liveRelay):
      guard relays[liveRelay]?.live == id else { return }
      relays[liveRelay]?.live = nil
      output.append(.report(.liveEnded(relay, outcome)))
    case .page(let rangeID, let piece):
      let events = pageEvents.removeValue(forKey: id) ?? []
      ranges[rangeID]?.outstanding[id] = nil
      if let limits = statuses[relay]?.limits { run(rangeID, feeding: .limits(limits), &output) }
      run(rangeID, feeding: .page(piece: piece, events, outcome), &output)
    case nil: return
    }
  }
}
