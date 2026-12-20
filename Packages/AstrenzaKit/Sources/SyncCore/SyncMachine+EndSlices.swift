import AstrenzaCore
import NostrKit
import RelayCore

// The end of the home timeline, loaded by slices of time from the relays (decision 0002, "End slices"): each slice
// pages the missing pieces of its seconds as a gap fill, newest first, one planned REQ per relay at a time, within the
// guardrails: back-off after a refusal, the wait on a metered path, offline or in the background for a slice that has
// to send, never an index relay, one slice at a time and none while a resume runs.
extension SyncMachine {
  /// Where the home timeline's gaps start, newest first over every author the plan routes, reachable or not (the
  /// authors the gap report does not list for another reason): each author's start (`gapLowerBounds`, else the
  /// window's start). A profile's deep coverage moves only its author's start, and an author's relays going down
  /// changes no start, so neither moves it; it changes within a run only when the plan's routes change. Nil before the
  /// start and when the plan routes no followed author.
  public var homeFloor: Int64? {
    guard account != nil else { return nil }
    let bounds = gapLowerBounds()
    var routed = plan.follows.filter { plan.unrouted[$0] == nil || plan.unrouted[$0] == .unreachable }
    #if DEBUG
      if endMutant == .floorFollowsReachability {
        routed = routed.filter { plan.unrouted[$0] == nil && !listedUnreachable.contains($0) }
      }
      if endMutant == .floorFollowsProfile { return routed.map { bounds[$0] ?? windowStart }.min() }
    #endif
    return routed.map { bounds[$0] ?? windowStart }.max()
  }

  /// A slice runs or waits (it is not a gap the user loads: `isFillingGap` leaves it out).
  public var isLoadingOlder: Bool { endSlices.isLoading }

  /// The relays a slice may ask: the plan's, never an index relay (they hold relay lists, not notes).
  private var sliceRelays: [RelayURL] {
    keeps(.endAsksIndexRelay) ? plan.relays.filter { !BootstrapRelays.isIndex($0) } : plan.relays
  }

  /// False only while a test breaks the rule `mutant` names.
  private func keeps(_ mutant: EndSliceMutant) -> Bool {
    #if DEBUG
      endMutant != mutant
    #else
      true
    #endif
  }

  /// A slice asked for: it waits for the running one and for a resume (a pull, a return) to end
  /// (`stepEndSlices`).
  mutating func loadOlder(_ request: EndSliceRequest) {
    endSlices.count += 1
    endSlices.waiting.append(WaitingSlice(number: endSlices.count, request: request))
  }

  /// After every input: a slice whose fill no longer pages ends, and the next waiting one starts once no slice and no
  /// resume runs.
  mutating func stepEndSlices(_ output: inout [SyncCommand]) {
    var changed = true
    while changed {
      changed = false
      for running in endSlices.running where !isFilling(running.fill) {
        finishSlice(running, &output)
        changed = true
      }
      if !endSlices.waiting.isEmpty, endSlices.running.isEmpty || !keeps(.endSlicesInParallel), !isResuming {
        startSlice(endSlices.waiting.removeFirst(), &output)
        changed = true
      }
    }
  }

  private mutating func startSlice(_ waiting: WaitingSlice, _ output: inout [SyncCommand]) {
    let slice = waiting.request.slice(unixNow: unixNow)
    guard let due = duePieces(waiting, slice) else { return }
    // A slice is a load the user's scrolling asked for: the backfill gives way to it, and loads its range again later.
    if isBackfilling { stopBackfill(again: true, &output) }
    fills += 1
    let fill = fills
    gapStops.noteAsked(slice, fill: fill)
    endSlices.running.append(RunningSlice(number: waiting.number, slice: slice, fill: fill, asked: Set(due.keys)))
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
  /// and the foreground, then for a relay out of back-off, then on a metered path or in mobile data mode for a tap.
  private mutating func duePieces(_ waiting: WaitingSlice, _ slice: ClosedRange<Int64>) -> [RelayURL: [GapPiece]]? {
    let number = waiting.number
    guard homeFloor != nil else {
      conclude(number, slice, .noRelay)
      return nil
    }
    var authors: [RelayURL: [PublicKey]] = [:]
    for relay in sliceRelays { authors[relay] = relays[relay]?.authors ?? [] }
    let pieces = GapPieces.plan(
      range: slice, order: .newestFirst, coverage: fillCoverage(.confirmed), relays: authors)
    if pieces.isEmpty, keeps(.coveredSliceWaitsOffline) || (pathAvailable && foreground) {
      askedNothing(number, slice)
      return nil
    }
    guard pathAvailable, foreground else {
      conclude(number, slice, .waiting(pathAvailable ? .background : .offline))
      return nil
    }
    let due = pieces.filter { !keeps(.endIgnoresBackoff) || !endSlices.backsOff($0.key, at: now) }
    guard !due.isEmpty else {
      if keeps(.endBackoffSliceAsEmpty) {
        let until = pieces.keys.compactMap { endSlices.backoffs[$0]?.until }.min() ?? now
        conclude(number, slice, .waitingForBackoff(until: until))
      } else {
        conclude(number, slice, .answered(holes: true, cut: false), moves: true)
      }
      return nil
    }
    if keeps(.endSliceOnMeteredPath), !waiting.request.tapped, mobileData || meteredPath {
      conclude(number, slice, .waiting(mobileData ? .mobileData : .meteredPath))
      return nil
    }
    return due
  }

  /// Nothing in the slice is missing: what the store holds there is all the relays have given. The slice is asked.
  private mutating func askedNothing(_ number: Int, _ slice: ClosedRange<Int64>) {
    conclude(number, slice, .answered(holes: holes(in: slice), cut: false), moves: true)
  }

  /// The slice's fill ended: the relays that closed or rate-limited it back off, and its outcome follows from who
  /// answered. The path's state wins: requests the path's drop or the background stopped make it wait, not fail.
  private mutating func finishSlice(_ running: RunningSlice, _ output: inout [SyncCommand]) {
    endSlices.running.removeAll { $0.number == running.number }
    let ends = gapStops.ends(of: running.fill)
    let limits = gapStops.rateLimits(of: running.fill)
    for relay in running.asked.sorted() {
      // A `rate-limited` relay's delay reaches the machine only through the transport's retry (`rateLimits(of:)`).
      switch ends[relay] {
      case .closed?, .rateLimited?: backOff(relay, relayDelay: limits[relay]?.relayDelay)
      case _ where limits[relay] != nil: backOff(relay, relayDelay: limits[relay]?.relayDelay)
      case _ where running.answered.contains(relay): endSlices.backoffs[relay] = nil
      default: break
      }
    }
    let paused = ends.values.contains { if case .stopped(.paused) = $0 { true } else { false } }
    if keeps(.pathDropAsFailed), paused || !pathAvailable || !foreground {
      return conclude(
        running.number, running.slice, .waiting(pathAvailable ? .background : .offline), sent: running.sent)
    }
    if keeps(.endFailureAsEmpty), running.answered.isEmpty {
      let stop = gapStops.stops(of: running.fill).first { $0 != .stalled(.pageBudget) } ?? .stalled(.unreachable)
      return conclude(running.number, running.slice, .failed(stop), sent: running.sent)
    }
    conclude(
      running.number, running.slice, .answered(holes: holes(in: running.slice), cut: gapStops.cut(of: running.fill)),
      moves: true, sent: running.sent)
  }

  /// The relay closed or rate-limited a slice's request: it is left out of the next slices for a while, longer each time
  /// in a row, or for the delay a `rate-limited` relay gave when that is longer.
  private mutating func backOff(_ relay: RelayURL, relayDelay: Interval?) {
    let strikes = (endSlices.backoffs[relay]?.strikes ?? 0) + 1
    endSlices.backoffs[relay] = EndBackoff(
      until: now + EndBackoff.wait(strikes: strikes, relayDelay: relayDelay), strikes: strikes)
  }

  /// An author the plan reads is still missing somewhere in the slice, by the coverage the machine asked to record (the
  /// slice's own claims are not confirmed yet when it ends): a relay that failed or was in back-off left its part.
  private func holes(in slice: ClosedRange<Int64>) -> Bool {
    !GapReport.compute(
      plan: plan, routes: routes, coverage: withLiveTime(askedCoverage, unixNow: unixNow), window: slice,
      unreachable: listedUnreachable
    ).missing.isEmpty
  }

  /// Keeps the slice's result; a slice that moves the end's position joins the asked slices.
  private mutating func conclude(
    _ number: Int, _ slice: ClosedRange<Int64>, _ outcome: EndSliceOutcome, moves: Bool = false, sent: Bool = false
  ) {
    if moves { endSlices.asked = ClosedRange.merged(endSlices.asked + [slice]) }
    endSlices.results[number] = EndSliceResult(
      slice: slice, outcome: outcome, askedDownTo: moves ? slice.lowerBound : nil, sent: sent)
    let oldest = number - GapStopLog.limit
    if endSlices.results.keys.contains(where: { $0 <= oldest }) {
      endSlices.results = endSlices.results.filter { $0.key > oldest }
    }
  }

  /// A page of a slice's range ended: an EOSE answer counts its relay as answering.
  mutating func slicePageEnded(_ range: SyncRange, outcome: RequestOutcome) {
    guard outcome.allEOSE else { return }
    for index in endSlices.running.indices where range.fills.contains(endSlices.running[index].fill) {
      endSlices.running[index].answered.insert(range.relay)
    }
  }

  /// A slice's range submitted a request.
  mutating func sliceSent(_ range: SyncRange) {
    for index in endSlices.running.indices where range.fills.contains(endSlices.running[index].fill) {
      endSlices.running[index].sent = true
    }
  }

  /// The fills of the end's running slices.
  var sliceFills: Set<Int> { Set(endSlices.running.map(\.fill)) }

  /// The holes of the asked slices, joined to the window's gap report (`homeGaps`): each contiguous asked range is
  /// reported on its own, so a stretch between the window and the slices that no slice asked is never a gap.
  func withAskedSlices(_ report: GapReport, over coverage: CoverageSnapshot) -> GapReport {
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
          plan: plan, routes: routes, coverage: coverage, window: range, unreachable: listedUnreachable))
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
    for (author, ranges) in other.unreachable {
      unreachable[author] = ClosedRange.merged((unreachable[author] ?? []) + ranges)
    }
    listed.merge(other.listed) { current, _ in current }
  }
}
