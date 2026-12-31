import AstrenzaCore
import NostrKit
import RelayCore

// The end of the home timeline, loaded by slices of time from the relays (decision 0002, "End slices"): each slice
// pages the missing pieces of its seconds as a gap fill, newest first, one planned REQ per relay at a time and never
// beside a load the user asked for or a retention (`SyncMachine+EndSliceLoads`), within the guardrails: back-off after
// a refusal, the wait on a metered path, offline or in the background for a slice that has to send, never an index
// relay, one slice at a time.
extension SyncMachine {
  /// Where the home timeline's gaps start, newest first over every author the plan routes, reachable or not (the
  /// authors the gap report does not list for another reason): each author's start (`gapLowerBounds`, else the
  /// window's start). A profile's deep coverage moves only its author's start, and an author's relays going down
  /// changes no start, so neither moves it; it changes within a run only when the plan's routes change. The account's own
  /// posts do not move it either; read alone, they start at the window. Nil before the start and when the plan routes
  /// nobody.
  public var homeFloor: Int64? {
    guard account != nil else { return nil }
    if config.mode == .ownRelays { return ownHomeFloor }
    let bounds = gapLowerBounds()
    var routed = plan.follows.filter { plan.unrouted[$0] == nil || plan.unrouted[$0] == .unreachable }
    #if DEBUG
      if endMutant == .floorFollowsReachability {
        routed = routed.filter { plan.unrouted[$0] == nil && !listedUnreachable.contains($0) }
      }
      if endMutant == .floorFollowsProfile { return routed.map { bounds[$0] ?? windowStart }.min() }
    #endif
    return routed.map { bounds[$0] ?? windowStart }.max() ?? plan.ownAuthor.map { _ in shownFrom ?? windowStart }
  }

  /// A slice runs or waits (it is not a gap the user loads: `isFillingGap` leaves it out).
  public var isLoadingOlder: Bool { endSlices.isLoading }

  /// The relays a slice may ask: the plan's, never an index relay (they hold relay lists, not notes).
  var sliceRelays: [RelayURL] {
    keeps(.endAsksIndexRelay) ? plan.relays.filter { !BootstrapRelays.isIndex($0) } : plan.relays
  }

  /// False only while a test breaks the rule `mutant` names.
  func keeps(_ mutant: EndSliceMutant) -> Bool {
    #if DEBUG
      endMutant != mutant
    #else
      true
    #endif
  }

  /// A slice asked for, which waits for the running one to end (`stepEndSlices`); or the shell read slice `number`'s
  /// result, kept until then however many slices ended since.
  mutating func endSliceInput(_ input: SyncInput) {
    switch input {
    case .loadOlder(let request):
      endSlices.count += 1
      endSlices.waiting.append(WaitingSlice(number: endSlices.count, request: request))
    case .endSliceTaken(let number): endSlices.results[number] = nil
    default: break
    }
  }

  /// A resume pages, waits for the resume budget, or waits for retention. A slice asked meanwhile may end busy; the
  /// shell asks it again once this is false (`Sync.loadOlder`).
  public var resumeRuns: Bool {
    isResuming || held.contains { $0.purpose == .resume }
  }

  /// After every input, until nothing changes: a running slice stops on a costly path (untapped) or beside other work
  /// (`busy(for:)`), so the input that started the other work stops it, a slice whose fill no longer pages ends, and
  /// the next waiting one starts once no slice runs. A stream held for a slice about to send goes out when none did.
  mutating func stepEndSlices(_ output: inout [SyncCommand]) {
    guard endSlices.isActive else { return }
    var changed = true
    while changed {
      changed = false
      stopSlicesThatMayNotGoOn(&output)
      for running in endSlices.running where !isFilling(running.fill) {
        finishSlice(running, &output)
        changed = true
      }
      if !endSlices.waiting.isEmpty, endSlices.running.isEmpty || !keeps(.endSlicesInParallel) {
        startSlice(endSlices.waiting.removeFirst(), &output)
        changed = true
      }
    }
    releaseHeldStreams(&output)
  }

  /// A running slice that was not tapped sends nothing more once the path is costly or mobile data mode is on.
  func costWait(for running: RunningSlice) -> EndWait? {
    var tapped = running.tapped
    #if DEBUG
      if endMutant == .sliceForgetsItsTap { tapped = false }
    #endif
    guard !tapped, keeps(.endSliceOnMeteredPath), mobileData || meteredPath else { return nil }
    return mobileData ? .mobileData : .meteredPath
  }

  /// Starts the slice, or ends it without sending (`duePieces`). The relays it is about to page hold their streams back
  /// meanwhile (`handoff`), so a stream the backfill's end would send, and the resume that sending it would start,
  /// never go out beside the slice; were other work to start there all the same, the slice ends busy.
  private mutating func startSlice(_ waiting: WaitingSlice, _ output: inout [SyncCommand]) {
    let slice = waiting.request.slice(unixNow: unixNow)
    guard let due = duePieces(waiting, slice) else { return }
    endSlices.handoff = Set(due.keys)
    defer { endSlices.handoff = [] }
    // A slice is a load the user's scrolling asked for: the backfill gives way to it, and loads its range again later.
    if isBackfilling { stopBackfill(again: true, &output) }
    guard !busy(for: Set(due.keys)) else { return conclude(waiting.number, slice, .waiting(.busy)) }
    fills += 1
    let fill = fills
    gapStops.noteAsked(slice, fill: fill)
    gapStops.pin(fill)
    endSlices.running.append(
      RunningSlice(
        number: waiting.number, slice: slice, fill: fill, tapped: waiting.request.tapped, asked: Set(due.keys)))
    for relay in sliceRelays {
      guard let relayPieces = due[relay] else { continue }
      let plans = relayPieces.map { piece in
        RangePlan(
          relay: relay, purpose: .gap, authors: piece.authors, since: piece.range.lowerBound,
          until: piece.range.upperBound, fills: [fill])
      }
      if keeps(.endSlicesInParallel) {
        queueFill(plans, fill: fill, over: .confirmed, order: .newestFirst, &output)
      } else {
        for plan in plans { queueFill([plan], fill: fill, over: .confirmed, order: .newestFirst, &output) }
      }
    }
  }

  /// The pieces the slice pages, by relay, or nil when it ends without sending. The order of the checks: a slice with
  /// nothing missing is a read of the store and ends at once, on every path; a slice that has to send waits for the path
  /// and the foreground, then for a relay out of back-off and able to serve it (no AUTH question open there), then on a
  /// metered path or in mobile data mode for a tap, and ends busy while a retention or a load the user asked for runs or
  /// waits on a relay it would page (`busy(for:)`): it never waits beside them. Where the relays may not or can not be
  /// asked, a slice they answered before is answered from the store (`answeredBefore`), its holes left for gap rows.
  private mutating func duePieces(_ waiting: WaitingSlice, _ slice: ClosedRange<Int64>) -> [RelayURL: [GapPiece]]? {
    let number = waiting.number
    guard homeFloor != nil else {
      conclude(number, slice, .noRelay)
      return nil
    }
    let pieces = missingPieces(slice)
    if pieces.isEmpty, keeps(.coveredSliceWaitsOffline) || (pathAvailable && foreground) {
      conclude(number, slice, asked(slice, over: fillCoverage(.asked)), moves: true)
      return nil
    }
    let costly = keeps(.endSliceOnMeteredPath) && !waiting.request.tapped && (mobileData || meteredPath)
    if !pathAvailable || costly, foreground, !pieces.isEmpty, answeredBefore(missing: pieces, atLeast: 0.5) {
      conclude(number, slice, asked(slice, over: fillCoverage(.asked)), moves: true)
      return nil
    }
    guard pathAvailable, foreground else {
      conclude(number, slice, .waiting(pathAvailable ? .background : .offline))
      return nil
    }
    let due = pieces.filter {
      statuses[$0.key]?.authQuestionOpen != true && (!keeps(.endIgnoresBackoff) || !endSlices.backsOff($0.key, at: now))
    }
    guard !due.isEmpty else {
      if answeredBefore(missing: pieces) {
        conclude(number, slice, asked(slice, over: fillCoverage(.asked)), moves: true)
      } else if keeps(.endBackoffSliceAsEmpty) {
        conclude(number, slice, noRelayToAsk(Array(pieces.keys)))
      } else {
        conclude(number, slice, .answered(holes: true, cut: false), moves: true)
      }
      return nil
    }
    if costly {
      conclude(number, slice, .waiting(mobileData ? .mobileData : .meteredPath))
      return nil
    }
    guard !busy(for: Set(due.keys)) else {
      conclude(number, slice, .waiting(.busy))
      return nil
    }
    return due
  }

  /// The pieces of the slice each relay of the plan has not completed in the confirmed coverage, now.
  private func missingPieces(_ slice: ClosedRange<Int64>) -> [RelayURL: [GapPiece]] {
    var authors: [RelayURL: [PublicKey]] = [:]
    for relay in sliceRelays { authors[relay] = relays[relay]?.authors ?? [] }
    return GapPieces.plan(range: slice, order: .newestFirst, coverage: fillCoverage(.confirmed), relays: authors)
  }

  /// Whether relays of the plan completed their whole part of a slice before, by the pieces still missing of it: at
  /// least one, and at least the share `atLeast` of those with authors. One dead relay in the plan would otherwise stop
  /// the end at every slice loaded in an earlier run, with the posts of all the others on the device.
  private func answeredBefore(missing: [RelayURL: [GapPiece]], atLeast share: Double = 0) -> Bool {
    let reading = sliceRelays.filter { relays[$0]?.authors.isEmpty == false }
    let complete = reading.count { missing[$0] == nil }
    return complete > 0 && Double(complete) >= share * Double(reading.count)
  }

  /// E5's third outcome: the slice has to send and no relay it needs may be asked now. It waits for the earliest
  /// back-off among them, or, with none in back-off (they cannot serve it now), for a tap.
  private func noRelayToAsk(_ relays: [RelayURL]) -> EndSliceOutcome {
    let ends = relays.filter { endSlices.backsOff($0, at: now) }.compactMap { endSlices.backoffs[$0]?.until }
    var until = ends.min()
    #if DEBUG
      if endMutant == .backoffUntilLatest { until = ends.max() }
    #endif
    return until.map { .waitingForBackoff(until: $0) } ?? .waiting(.relaysCannotServe)
  }

  /// The slice's fill ended: the relays that closed or rate-limited one of its requests back off, and its outcome
  /// follows from who answered a request of it, in this run or before (`answeredBefore`). A stop (the path's cost,
  /// other work) and the path's state win: requests they stopped make it wait, not fail. A slice that sent nothing and
  /// that no relay answered before waits as at its start (`noRelayToAsk`) while anything is missing in it.
  private mutating func finishSlice(_ running: RunningSlice, _ output: inout [SyncCommand]) {
    endSlices.running.removeAll { $0.number == running.number }
    defer { gapStops.unpin(running.fill) }
    let ends = gapStops.ends(of: running.fill)
    noteBackoffs(running, answered: running.answered)
    let sent = !running.sentTo.isEmpty
    if let wait = running.stoppedFor {
      return conclude(running.number, running.slice, .waiting(wait), sent: sent)
    }
    let paused = ends.values.contains { if case .stopped(.paused) = $0 { true } else { false } }
    if keeps(.pathDropAsFailed), paused || !pathAvailable || !foreground {
      return conclude(running.number, running.slice, .waiting(pathAvailable ? .background : .offline), sent: sent)
    }
    let missing = missingPieces(running.slice)
    if !sent {
      guard missing.isEmpty || answeredBefore(missing: missing) else {
        return conclude(running.number, running.slice, noRelayToAsk(missing.keys.sorted()))
      }
    } else if keeps(.endFailureAsEmpty), running.answered.isEmpty, !answeredBefore(missing: missing) {
      return conclude(running.number, running.slice, unanswered(running, ends: ends), sent: sent)
    }
    var outcome = asked(running.slice, over: fillCoverage(.asked))
    if case .answered(let holes, _, let unreachable) = outcome {
      outcome = .answered(holes: holes, cut: gapStops.cut(of: running.fill), unreachable: unreachable)
    }
    conclude(running.number, running.slice, outcome, moves: true, sent: sent)
  }

  /// No relay answered a request the slice sent. One whose relays stopped it without closing anything (an AUTH question
  /// opened there, the relay cannot serve the account) waits as at its start. Otherwise it failed, with the first stop
  /// of a relay it asked.
  private func unanswered(_ running: RunningSlice, ends: [RelayURL: GapRelayEnd]) -> EndSliceOutcome {
    let stops = gapStops.stops(of: running.fill).filter { $0 != .backfillStopped }
    let closed =
      !gapStops.closes(of: running.fill).isEmpty
      || ends.values.contains {
        switch $0 {
        case .closed, .rateLimited: true
        default: false
        }
      }
    if !closed, !stops.isEmpty, stops.allSatisfy({ $0 == .stalled(.auth) || $0 == .cannotServe }) {
      return noRelayToAsk(running.asked.sorted())
    }
    return .failed(stops.first { $0 != .stalled(.pageBudget) } ?? .stalled(.unreachable))
  }

  /// The relays that closed one of the slice's requests (CLOSED with any reason, also one the transport sent again and
  /// that then went on) or rate-limited it back off, and so does one that stayed silent while another answered; one that
  /// answered and did none of that leaves its back-off.
  private mutating func noteBackoffs(_ running: RunningSlice, answered: Set<RelayURL>) {
    let ends = gapStops.ends(of: running.fill)
    let limits = gapStops.rateLimits(of: running.fill)
    let closes = gapStops.closes(of: running.fill)
    for relay in running.asked.sorted() {
      switch ends[relay] {
      case .closed?, .rateLimited?: backOff(relay, relayDelay: limits[relay]?.relayDelay)
      case _ where limits[relay] != nil || closes.contains(relay): backOff(relay, relayDelay: limits[relay]?.relayDelay)
      case _ where answered.contains(relay): endSlices.backoffs[relay] = nil
      // Every slice would wait for it again until its time ran out. Only while another relay answers: with none, the
      // network may be what is silent, and a tap then asks all of them again.
      case .stopped(.stalled(.silent))? where !answered.isEmpty, .cutByTime? where !answered.isEmpty:
        backOff(relay, relayDelay: nil)
      default: break
      }
    }
  }

  /// The relay closed, rate-limited or never answered a slice's request: it is left out of the next slices for a while,
  /// longer each time in a row, or for the delay a `rate-limited` relay gave when that is longer.
  mutating func backOff(_ relay: RelayURL, relayDelay: Interval?) {
    let strikes = (endSlices.backoffs[relay]?.strikes ?? 0) + 1
    endSlices.backoffs[relay] = EndBackoff(strikes: strikes, relayDelay: relayDelay, now: now)
  }

  /// An asked slice's outcome, by `coverage`: whether an author the plan reads is still missing somewhere in it (a
  /// relay that failed or was in back-off left its part) and whether an author listed unreachable is.
  func asked(_ slice: ClosedRange<Int64>, over coverage: CoverageSnapshot) -> EndSliceOutcome {
    let report = GapReport.compute(
      plan: plan, routes: routes, coverage: withLiveTime(coverage, unixNow: unixNow), window: slice,
      unreachable: listedUnreachable, own: ownRelayGaps())
    return .answered(holes: !report.missing.isEmpty, cut: false, unreachable: !report.unreachable.isEmpty)
  }

  /// The slice's result once the writes of what it fetched settled, failed ones included: whether a hole is left, and
  /// whether an unreachable author is missing, by the confirmed coverage. The machine decides them when the slice ends,
  /// by the coverage it asked to record (a write the shell has not answered yet); the shell settles them before it
  /// hands the result on (`Sync.loadOlder`).
  public func settled(_ result: EndSliceResult) -> EndSliceResult {
    guard case .answered(_, let cut, _) = result.outcome,
      case .answered(let holes, _, let unreachable) = asked(result.slice, over: coverage)
    else { return result }
    var result = result
    result.outcome = .answered(holes: holes, cut: cut, unreachable: unreachable)
    return result
  }

  /// Keeps the slice's result until the shell takes it; a slice that moves the end's position joins the asked slices.
  private mutating func conclude(
    _ number: Int, _ slice: ClosedRange<Int64>, _ outcome: EndSliceOutcome, moves: Bool = false, sent: Bool = false
  ) {
    if moves { endSlices.asked = ClosedRange.merged(endSlices.asked + [slice]) }
    endSlices.results[number] = EndSliceResult(
      slice: slice, outcome: outcome, askedDownTo: moves ? slice.lowerBound : nil, sent: sent, endedAt: now)
  }

  /// A page of a slice's range ended: an EOSE answer counts its relay as answering, a CLOSED as closing (its back-off).
  mutating func slicePageEnded(_ range: SyncRange, outcome: RequestOutcome) {
    let fills = range.fills.filter(sliceFills.contains)
    guard !fills.isEmpty else { return }
    if outcome.ends.contains(where: { if case .closed = $0 { true } else { false } }) {
      gapStops.noteClosed(relay: range.relay, fills: fills)
    }
    guard outcome.allEOSE else { return }
    for index in endSlices.running.indices where fills.contains(endSlices.running[index].fill) {
      endSlices.running[index].answered.insert(range.relay)
    }
  }

  /// A request of the range went out: the slices it pages for, alone or with a fill the user asked for, sent it.
  mutating func sliceSent(_ range: SyncRange) {
    for index in endSlices.running.indices where range.fills.contains(endSlices.running[index].fill) {
      endSlices.running[index].sentTo.insert(range.relay)
    }
  }

  /// The fills of the end's running slices.
  var sliceFills: Set<Int> { Set(endSlices.running.map(\.fill)) }

  /// The holes of the asked slices, joined to the window's gap report (`homeGaps`): each contiguous asked range is
  /// reported on its own, so a stretch between the window and the slices that no slice asked is never a gap.
  func withAskedSlices(
    _ report: GapReport, over coverage: CoverageSnapshot, recorded: CoverageSnapshot
  ) -> GapReport {
    var report = report
    var asked = endSlices.asked
    #if DEBUG
      if endMutant == .sliceAsFloor, let lowest = asked.first?.lowerBound {
        asked = [lowest...max(lowest, windowStart)]
      }
    #endif
    for range in asked {
      report.join(
        GapReport.compute(
          plan: plan, routes: routes, coverage: coverage, window: range, unreachable: listedUnreachable,
          own: ownRelayGaps(), recorded: recorded))
    }
    return report
  }
}

extension GapReport {
  /// Adds another report's missing ranges and listings (over another window of the same plan).
  mutating func join(_ other: GapReport) {
    for (author, ranges) in other.missing {
      missing[author] = ClosedRange.merged((missing[author] ?? []) + ranges)
    }
    for (author, ranges) in other.answered {
      answered[author] = ClosedRange.merged((answered[author] ?? []) + ranges)
    }
    for (author, ranges) in other.unreachable {
      unreachable[author] = ClosedRange.merged((unreachable[author] ?? []) + ranges)
    }
    listed.merge(other.listed) { current, _ in current }
  }
}
