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
    let planned = OutboxPlanner.burstOrder(plan, budget: config.budget.resume)
    // The connected ones first: those that do not answer would keep the few places from them.
    let order = planned.filter { statuses[$0]?.link == .open } + planned.filter { statuses[$0]?.link != .open }
    let resuming = Set(ranges.values.filter { $0.purpose == .resume }.map(\.relay))
    queueResume(order.filter { !resuming.contains($0) }, &output)
  }

  /// A resume runs: relays page their newest pages, or wait for the resume budget while the path is up and the app is
  /// in the foreground (pull-to-refresh spins while it does). Held paging (no path, the background) is not running.
  public var isResuming: Bool {
    ranges.values.contains { $0.purpose == .resume } || (!resumeQueue.isEmpty && pathAvailable && foreground)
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

  /// The relay's newest page down to just above each author's previous coverage (or the initial window), and its live
  /// stream. Authors are paged in groups by where their coverage ends (`resumeGroups`): only the delta is fetched.
  private mutating func startResume(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard let state = relays[relay], !state.authors.isEmpty else { return }
    let until = unixNow
    relays[relay]?.pagedUntil = until
    relays[relay]?.followUps = 0
    relays[relay]?.resumeShort = false
    // The stream this resume replaces ends its piece first, so the resume pages only from where the stream ended.
    endPiece(relay, &output)
    let groups = resumeGroups(state.authors, on: relay).filter { $0.since <= until }
    if groups.isEmpty {
      // Covered up to now already.
      output.append(.report(.resumed(relay, .complete)))
    }
    // The pages go first: a stream that would take every slot waits for them (`submitLive`).
    for group in groups {
      startRange(
        RangePlan(relay: relay, purpose: .resume, authors: group.authors, since: group.since, until: until), &output)
    }
    submitLive(relay, &output)
  }

  /// The relay's authors by the second their resume starts at (just above their coverage, or the window start), oldest
  /// first; above `config.resumeGroups` groups the oldest two merge, down to the older bound.
  func resumeGroups(_ authors: [PublicKey], on relay: RelayURL) -> [(since: Int64, authors: [PublicKey])] {
    var bySince: [Int64: [PublicKey]] = [:]
    for author in authors {
      let since = knownCoverage.covered(author, on: relay).last.map { $0.upperBound + 1 } ?? windowStart
      bySince[since, default: []].append(author)
    }
    var groups = bySince.keys.sorted().map { (since: $0, authors: bySince[$0] ?? []) }
    while groups.count > max(1, config.resumeGroups) {
      let oldest = groups.removeFirst()
      groups[0] = (since: oldest.since, authors: oldest.authors + groups[0].authors)
    }
    return groups
  }

  // MARK: - Ranges

  /// Starts a pager for the authors on the relay, or holds it while retention waits or runs.
  mutating func startRange(_ plan: RangePlan, restarts: Int = 0, _ output: inout [SyncCommand]) {
    let relay = plan.relay
    guard cannotServe[relay] == nil else { return }
    guard retention == .idle else {
      // The same range asked for again while held pages once, for every fill that asked.
      if let index = held.firstIndex(where: { $0.pages(as: plan) }) {
        held[index].fills += plan.fills.filter { !held[index].fills.contains($0) }
      } else {
        held.append(plan)
      }
      return
    }
    let status = statuses[relay]
    let limits = status?.limits ?? EffectiveLimits(information: RelayInformation(), learned: LearnedLimits())
    let filter = Filter(authors: plan.authors, kinds: config.kinds, since: plan.since)
    let maxPages = plan.maxPages ?? (plan.purpose == .resume ? config.resumePages : config.gapPages)
    // A fill's pieces go out one planned REQ at a time (`FillQueue`); a resume's pieces page together.
    var serial = plan.purpose == .gap
    #if DEBUG
      if fillMutant == .piecesInParallelPerRelay { serial = false }
      if endMutant == .endSlicesInParallel, !sliceFills.isDisjoint(with: plan.fills) { serial = false }
    #endif
    let pager = RangePager(
      relay: relay, filter: filter, until: plan.until, pageLimit: config.pageLimit, limits: limits,
      learned: status?.learned ?? LearnedLimits(), knownCap: pageCaps.cap(relay: relay, now: now),
      splitKindClasses: true, maxPages: maxPages, serial: serial)
    nextRange += 1
    let forSlice = !plan.fills.isEmpty && sliceFills.isSuperset(of: plan.fills)
    let limit =
      plan.purpose == .resume
      ? config.resumeTimeLimit : forSlice ? min(config.sliceTimeLimit, config.gapTimeLimit) : config.gapTimeLimit
    var range = SyncRange(
      id: nextRange, relay: relay, purpose: plan.purpose, authors: plan.authors, since: plan.since, until: plan.until,
      pager: pager, fills: plan.fills, queue: plan.queue)
    range.restarts = restarts
    range.maxPages = maxPages
    range.deadline = plan.deadline ?? now + limit
    ranges[range.id] = range
    if let queue = plan.queue { fillQueues[queue]?.started = true }
    if let deadline = plan.deadline, deadline <= now {
      // A fill's piece held for retention, paged again or next in its queue after the fill's time on the relay ran out
      // (its timer not handled yet): it sends nothing, and the relay's part of the fill ends cut by time.
      end(range.id, .stopped(.timeLimit), &output)
      return
    }
    output.append(.recordFilterShape(relay, pager.filter.shape))
    if status?.authQuestionOpen ?? false {
      // Nothing on this relay can complete while the question is open: stall at once, sending nothing.
      end(range.id, .stalled(.auth), &output)
      return
    }
    yieldSlotsToPages(relay, &output)
    ranges[range.id]?.timed = true
    output.append(.scheduleTimer(.range(range.id), at: range.deadline))
    run(range.id, feeding: .start, &output)
  }

  /// Drops ranges held for retention that match, reporting each as stopped (a paused app or a dropped relay must not
  /// page when retention finishes). A fill's queue ends with its dropped piece, and as after a queue's last piece, the
  /// relay's stream that waited for its pieces goes out again: no range of the queue is left to end and send it.
  mutating func dropHeld(_ stop: RangeStop, _ output: inout [SyncCommand], where matches: (RangePlan) -> Bool) {
    var queued: Set<RelayURL> = []
    for plan in held where matches(plan) {
      output.append(.report(.rangeStopped(plan.relay, plan.since...plan.until, stop)))
      if plan.purpose == .gap { gapStops.append(stop, fills: plan.fills) }
      if heldPieceDropped(plan, stop) { queued.insert(plan.relay) }
      if plan.purpose == .resume {
        output.append(.report(.resumed(plan.relay, .incomplete(stop))))
        relays[plan.relay]?.resumeShort = true
      }
    }
    held.removeAll(where: matches)
    for relay in queued.sorted() { liveAfterRanges(relay, &output) }
  }

  /// Feeds the range's pager and carries out what it says. A fill's page asked for once the fill's time on the relay
  /// ran out (its answer handled before the timer: the next planner part, a confirmation, the next page) is never
  /// sent: the range ends cut by time there and then, keeping what its answered pages proved, as the timer would have.
  mutating func run(_ id: Int, feeding input: RangePager.Input, _ output: inout [SyncCommand]) {
    guard var range = ranges[id] else { return }
    var commands = range.pager.handle(input)[...]
    pageCaps.disprove(relay: range.relay, returned: range.pager.largestPage)
    ranges[id] = range
    while let command = commands.popFirst() {
      guard ranges[id] != nil else { return }
      switch command {
      case .fetch where range.purpose == .gap && range.deadline <= now:
        end(id, .stopped(.timeLimit), &output)
        return
      case .fetch(let piece, let planned):
        // A slice's request goes out only while nothing keeps the slice from paging there.
        if sliceMayNotSend(id, &output) { return }
        let filter: Filter
        switch recheck(id, piece: piece, planned) {
        case .send(let asked): filter = asked
        case .skipped(let next):
          // What the part's end starts (the next part, the range's end) is dispatched first, through the same checks.
          commands = next[...] + commands
          continue
        }
        let request = newRequestID("page")
        owners[request] = .page(range: id, piece: piece)
        ranges[id]?.outstanding[request] = piece
        sliceSent(range)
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
    if range.timed { output.append(.cancelTimer(.range(id))) }
    for request in range.outstanding.keys.sorted(by: { $0.description < $1.description }) {
      keepLateReports(of: range, request)
      owners[request] = nil
      pageEvents[request] = nil
      output.append(.cancel(range.relay, request))
    }
    if let cap = range.pager.provenCap {
      // A pager's proof counts once, when it stops (`ObservedPageCaps`).
      pageCaps.record(cap, relay: range.relay, at: now)
    }
    let reachedTop = settle(range, how, &output)
    // A resume page that recorded no coverage up to its upper end: nothing more is paged up to the stream for now.
    if range.purpose == .resume, !reachedTop { relays[range.relay]?.resumeShort = true }
    // The stream yielded its slots to a fill (the end's slices, one after another while the user scrolls): what it
    // missed is paged with a new follow-up budget, as after any other request it yielded to (`slotWanted`).
    if range.purpose == .gap, relays[range.relay]?.liveWanted == true { relays[range.relay]?.followUps = 0 }
    liveAfterRanges(range.relay, &output)
    // After the stream's check: the fill's next piece, waiting, kept the stream from going out between two pieces.
    pieceEnded(range, how, &output)
    if range.purpose == .resume {
      // The relay's last resume page ended: the seconds up to its stream are paged.
      pageUpToLive(range.relay, &output)
      pumpResume(&output)
    }
    startRetentionIfIdle(&output)
  }

  /// Pages a range again from its start, as a new pager with the same plan and fills: its session was replaced, so the
  /// answers of its pages never come. Ending it instead would report the relay unreachable and leave its fills with a
  /// stop that only the replacement caused. A relay that can no longer serve ends the range as before. While retention
  /// waits, the new pager is held for it like any range asked for then, so the range no longer pages: retention may
  /// run once it was the last.
  mutating func restartRange(_ id: Int, _ output: inout [SyncCommand]) {
    guard let range = ranges[id] else { return }
    guard cannotServe[range.relay] == nil else {
      end(id, .stalled(.unreachable), &output)
      return
    }
    guard range.purpose == .resume || range.pagesLeft > 0 else {
      // The fill's pages on the relay are spent: what its answered pages fetched is kept.
      end(id, .stalled(.pageBudget), &output)
      return
    }
    ranges[id] = nil
    if range.timed { output.append(.cancelTimer(.range(id))) }
    for request in range.outstanding.keys.sorted(by: { $0.description < $1.description }) {
      owners[request] = nil
      pageEvents[request] = nil
      output.append(.cancel(range.relay, request))
    }
    forgetFailedWritesForMutant(range.relay)
    startPlanned(range.planAgain(), restarts: range.restarts, &output)
    startRetentionIfIdle(&output)
  }

  /// A range starting again keeps the relay's failed writes (`CoverageRecorder.failedWrites`); only the mutant drops
  /// them.
  private mutating func forgetFailedWritesForMutant(_ relay: RelayURL) {
    #if DEBUG
      if endMutant == .failedWriteForgottenOnRestart { recorder.failedWrites[relay] = nil }
    #endif
  }

  /// What a range's end leaves: coverage, a restart with new limits, or a stop report. True when coverage up to the
  /// range's upper end was recorded, or a new pager took the range over.
  private mutating func settle(_ range: SyncRange, _ how: RangeEnd, _ output: inout [SyncCommand]) -> Bool {
    if case .stalled(.limitsChanged) = how, range.restarts < config.limitsRestarts,
      range.purpose == .resume || range.pagesLeft > 0
    {
      // The relay's limits changed under the pager: a new pager plans with the new ones.
      forgetFailedWritesForMutant(range.relay)
      startPlanned(range.planAgain(), restarts: range.restarts + 1, &output)
      return true
    }
    // A gap fill (UX-3) that stops in the middle keeps the pages that ended with EOSE; a resume does not: the next
    // resume pages again from the coverage.
    #if DEBUG
      if endMutant == .sliceClaimsBelowFetched, !sliceFills.isDisjoint(with: range.fills),
        case .fetchedTops = CoverageRecorder.claim(how, keepsTopWhenInterrupted: true)
      {
        let whole = CoverageInterval(
          relay: range.relay, shape: range.pager.filter.shape, since: range.since, until: range.until)
        return completed(range, whole, &output)
      }
    #endif
    switch CoverageRecorder.claim(how, keepsTopWhenInterrupted: range.purpose == .gap) {
    case .whole where !range.dropped.isEmpty:
      // Authors dropped part way claim only what their pages proved, the others all of the range.
      return claimedTops(range, &output).reachedTop
    case .whole(let interval): return completed(range, interval, &output)
    case .fetchedTops(let stop): return partial(range, stop, &output)
    case .nothing(let stop):
      stopped(range, stop, &output)
      return false
    }
  }

  /// Records the completed interval, cut above the newest event that was not stored; true when the recorded part
  /// reaches the range's upper end.
  private mutating func completed(
    _ range: SyncRange, _ interval: CoverageInterval, _ output: inout [SyncCommand]
  ) -> Bool {
    let kept = record(interval, of: range, &output)
    let reachedTop = (kept?.until ?? range.since - 1) >= range.until
    guard range.purpose == .resume else { return reachedTop }
    if let kept, kept.since == interval.since {
      output.append(.report(.resumed(range.relay, .complete)))
    } else {
      output.append(.report(.resumed(range.relay, .gap(interval.since...((kept?.since ?? interval.until + 1) - 1)))))
    }
    return reachedTop
  }

  /// Records an interval of the range through the recorder; returns what was recorded.
  private mutating func record(
    _ interval: CoverageInterval, of range: SyncRange, _ output: inout [SyncCommand]
  ) -> CoverageInterval? {
    let kept = recorder.recordPaged(
      interval, sent: range.pager.filter.shape, unstoredNewest: range.unstoredNewest, unstored: range.unstored,
      &output)
    if let kept { searchAnswered(range, until: kept.until) }
    return kept
  }

  /// A range that stopped with part of it fetched (out of pages, out of time, or at a second too busy to page): the top
  /// each author's pieces fetched is recorded, and the rest below is a gap (S2, UX-3); true when every author of the
  /// range was recorded up to its upper end.
  private mutating func partial(_ range: SyncRange, _ stop: RangeStop, _ output: inout [SyncCommand]) -> Bool {
    output.append(.report(.rangeStopped(range.relay, range.since...range.until, stop)))
    if range.purpose == .gap { gapStops.append(stop, fills: range.fills) }
    let (kept, reachedTop) = claimedTops(range, &output)
    guard range.purpose == .resume else { return reachedTop }
    let lower = reachedTop ? kept.map(\.since).max() ?? range.until + 1 : range.until + 1
    output.append(
      .report(.resumed(range.relay, lower > range.since ? .gap(range.since...(lower - 1)) : .complete)))
    return reachedTop
  }

  /// Records the top each author's pieces fetched; returns what was recorded, and whether every author of the range
  /// was recorded up to its upper end.
  private mutating func claimedTops(
    _ range: SyncRange, _ output: inout [SyncCommand]
  ) -> (kept: [CoverageInterval], reachedTop: Bool) {
    let kept = Self.fetchedTops(of: range).compactMap { record($0, of: range, &output) }
    let recorded = Set(kept.filter { $0.until >= range.until }.flatMap { $0.shape.authors ?? [] })
    return (kept, !recorded.isEmpty && Set(range.pager.filter.authors ?? []).isSubset(of: recorded))
  }

  /// The top of the range each author's pieces fetched (`CoverageRecorder.fetchedTops`), the authors a fill's range
  /// dropped part way included.
  static func fetchedTops(of range: SyncRange) -> [CoverageInterval] {
    CoverageRecorder.fetchedTops(
      relay: range.relay, pager: range.pager, since: range.since, until: range.until, dropped: range.dropped.tops,
      unproven: range.dropped.unproven)
  }

  private mutating func stopped(_ range: SyncRange, _ stop: RangeStop, _ output: inout [SyncCommand]) {
    output.append(.report(.rangeStopped(range.relay, range.since...range.until, stop)))
    if range.purpose == .gap { gapStops.append(stop, fills: range.fills) }
    guard range.purpose == .resume else { return }
    output.append(.report(.resumed(range.relay, .incomplete(stop))))
  }
}

extension SyncRange {
  /// The pages a fill's piece has left of the fill's count on the relay.
  var pagesLeft: Int { maxPages - pager.pagesSent }

  /// The range paged again from its start under a new pager: a resume with a fresh budget and time, a fill's piece with
  /// what the fill has left on the relay.
  func planAgain() -> RangePlan {
    var plan = RangePlan(relay: relay, purpose: purpose, authors: authors, since: since, until: until, fills: fills)
    if purpose == .gap {
      plan.queue = queue
      plan.maxPages = pagesLeft
      plan.deadline = deadline
    }
    return plan
  }
}
