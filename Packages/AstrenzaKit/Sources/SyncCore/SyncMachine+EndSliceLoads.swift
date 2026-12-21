import AstrenzaCore
import NostrKit
import RelayCore

// A slice of the end beside the other loads (decision 0002, "End slices"). It never cancels a request of its own to let
// another load go: it sends nothing on a relay where another load has a request out or queued, and its request waits
// until the relay is free of it, the wait not counting toward its time limit. It stops when the path turns costly, the
// relays it is about to page hold their streams back, and what arrives for its requests after its range ended still
// reaches it.
extension SyncMachine {
  // MARK: - The path's cost

  /// Mobile data mode turned on or off: one replan under the other budget, after the stop of the slices it makes
  /// costly, so a slice the replan would leave fewer relays is stopped, not answered by the parts left.
  mutating func mobileDataChanged(_ on: Bool, _ output: inout [SyncCommand]) {
    guard on != mobileData else { return }
    mobileData = on
    stopCostlySlices(&output)
    if account != nil { apply(replan(), &output) }
  }

  /// An untapped running slice sends nothing more once the path is costly or mobile data mode is on: run before a
  /// replan, so the slice is stopped, not answered by the parts the new plan leaves it.
  mutating func stopCostlySlices(_ output: inout [SyncCommand]) {
    for running in endSlices.running where running.costStop == nil && isFilling(running.fill) {
      guard let wait = costWait(for: running) else { continue }
      stopSlice(running.fill, for: wait, &output)
    }
  }

  /// Stops slice fill `fill` for `wait`: its ranges end keeping what their answered pages proved, its held pieces and
  /// waiting pieces ask nothing, and it waits (`finishSlice`). A range or held piece it shares with another fill pages on
  /// for that one.
  mutating func stopSlice(_ fill: Int, for wait: EndWait, _ output: inout [SyncCommand]) {
    for index in endSlices.running.indices where endSlices.running[index].fill == fill {
      endSlices.running[index].costStop = wait
    }
    for index in held.indices where held[index].fills.count > 1 { held[index].fills.removeAll { $0 == fill } }
    leaveQueues(fill)
    dropHeld(.backfillStopped, &output) { $0.fills == [fill] }
    for id in ranges.keys.sorted() {
      guard let range = ranges[id], range.fills.contains(fill) else { continue }
      if range.fills == [fill] {
        end(id, .stopped(.backfillStopped), &output)
      } else {
        ranges[id]?.fills.removeAll { $0 == fill }
      }
    }
  }

  // MARK: - Other loads first

  /// Fills that belong only to slices of the end (none: not a slice's).
  func onlySlices(_ fills: [Int]) -> Bool {
    let slices = sliceFills
    return !fills.isEmpty && !slices.isEmpty && fills.allSatisfy(slices.contains)
  }

  /// The range pages only for slices of the end.
  func pagesOnlyForSlices(_ range: SyncRange) -> Bool {
    onlySlices(range.fills)
  }

  /// The range pages for a slice, alone or with a fill the user asked for (one request serves both).
  func carriesSlice(_ range: SyncRange) -> Bool {
    !sliceFills.isDisjoint(with: range.fills)
  }

  /// Another load has a request out or queued on the relay: a range that does not page only for slices (a resume, a
  /// gap the user loads, the backfill), a query range, a resume waiting for the budget, another fill's pieces waiting
  /// in a queue or held for retention.
  func otherLoads(on relay: RelayURL, besides id: Int) -> Bool {
    ranges.values.contains { $0.relay == relay && $0.id != id && !pagesOnlyForSlices($0) }
      || !queries.ranges(on: relay).isEmpty
      || resumeQueue.contains(relay)
      || fillQueues.values.contains { $0.relay == relay && !$0.waiting.isEmpty && !onlySlices($0.fills) }
      || held.contains { $0.relay == relay && !onlySlices($0.fills) }
  }

  /// A slice's page request is about to go out while another load is on its relay: it waits (`sendWaitingFetches`),
  /// never sent beside it, and the time its limit has left waits with it. Its range's timer then bounds the wait itself
  /// (`longestWait`): a request still waiting then ends the relay's part, which sent nothing more (`sliceWaitedOut`).
  mutating func sliceRequestWaits(_ id: Int, piece: Int, _ filter: Filter, _ output: inout [SyncCommand]) -> Bool {
    guard keeps(.sliceIgnoresOtherLoads), let range = ranges[id], pagesOnlyForSlices(range),
      otherLoads(on: range.relay, besides: id)
    else { return false }
    ranges[id]?.waitingFetches.append(WaitingFetch(piece: piece, filter: filter))
    guard keeps(.sliceWaitCountsTowardLimit), range.timeLeft == nil else { return true }
    ranges[id]?.timeLeft = range.deadline - now
    setDeadline(id, Self.later(now, by: longestWait), &output)
    return true
  }

  /// How long a slice's request waits behind other loads: twice the time a gap fill may page, so a load that was on the
  /// relay when the wait began, a tap's included, always ends first; only a chain of them waits it out. Not the time a
  /// slice may page itself: a tap that started with the wait would time out at the same instant as the wait, and which
  /// of two timers due together fires first is the shell's.
  var longestWait: Interval {
    let (doubled, overflow) = config.gapTimeLimit.milliseconds.multipliedReportingOverflow(by: 2)
    return .milliseconds(overflow ? .max : doubled)
  }

  /// Sends the slices' page requests that waited, on every relay no other load is on now, through the same checks as
  /// any request (the time limit, the recheck of the coverage), with the time their limit had left when they began to
  /// wait. True when one was sent or its range ended.
  mutating func sendWaitingFetches(_ output: inout [SyncCommand]) -> Bool {
    var sent = false
    for id in ranges.keys.sorted() {
      guard let range = ranges[id], !range.waitingFetches.isEmpty, !otherLoads(on: range.relay, besides: id) else {
        continue
      }
      ranges[id]?.waitingFetches = []
      if let left = range.timeLeft {
        ranges[id]?.timeLeft = nil
        setDeadline(id, Self.later(now, by: left), &output)
      }
      dispatch(id, range.waitingFetches.map { .fetch(piece: $0.piece, $0.filter) }[...], &output)
      sent = true
    }
    return sent
  }

  /// The range's timer fired: its time limit, or the bound of its slice's wait behind other loads.
  mutating func rangeTimedOut(_ id: Int, _ output: inout [SyncCommand]) {
    guard let range = ranges[id] else { return }
    if !range.waitingFetches.isEmpty, keeps(.sliceWaitCountsTowardLimit) {
      sliceWaitedOut(id, &output)
    } else {
      end(id, .stopped(.timeLimit), &output)
    }
  }

  /// The range's timer fired while its slice's request waited behind other loads: the relay's part of the slice ends,
  /// keeping what its answered pages proved, and the slice notes that it waited there.
  mutating func sliceWaitedOut(_ id: Int, _ output: inout [SyncCommand]) {
    guard let range = ranges[id] else { return }
    for index in endSlices.running.indices where range.fills.contains(endSlices.running[index].fill) {
      endSlices.running[index].waitedOut.insert(range.relay)
    }
    end(id, .stopped(.backfillStopped), &output)
  }

  private mutating func setDeadline(_ id: Int, _ deadline: Instant, _ output: inout [SyncCommand]) {
    ranges[id]?.deadline = deadline
    if ranges[id]?.timed == true { output.append(.scheduleTimer(.range(id), at: deadline)) }
  }

  /// `instant + interval`, saturated.
  static func later(_ instant: Instant, by interval: Interval) -> Instant {
    let (sum, overflow) = instant.milliseconds.addingReportingOverflow(interval.milliseconds)
    return Instant(milliseconds: overflow ? (interval.milliseconds > 0 ? .max : .min) : sum)
  }

  // MARK: - Reports after a range ended

  /// A slice's range ended with this request out (`end` cancels it): what still arrives for it, until its end is
  /// reported, belongs to the slice (`lateRequests`).
  mutating func keepLateReports(of range: SyncRange, _ request: RequestID) {
    let fills = range.fills.filter(sliceFills.contains)
    guard keeps(.lateReportDropped), !fills.isEmpty else { return }
    endSlices.lateRequests[request] = LateSliceRequest(
      relay: range.relay, fills: fills, shape: range.pager.filter.shape, window: range.since...range.until)
  }

  /// Events of a slice's request that arrived after its range ended. The range claimed only above the seconds this
  /// request asked (one above the oldest event its answered pages showed), so an event the store did not write lies in
  /// the hole it left; what another load claimed over those seconds meanwhile, from an answer without that event, is
  /// withdrawn: the seconds of the events not written, nothing more.
  mutating func lateSliceEvents(
    _ relay: RelayURL, _ id: RequestID, _ events: [Event], unstored: [EventID], _ output: inout [SyncCommand]
  ) {
    guard let late = endSlices.lateRequests[id], late.relay == relay, !unstored.isEmpty else { return }
    let missing = Set(unstored)
    let seconds = events.filter { missing.contains($0.id) && late.window.contains($0.createdAt) }.map(\.createdAt)
    guard let oldest = seconds.min(), let newest = seconds.max() else { return }
    recorder.withdraw(CoverageInterval(relay: relay, shape: late.shape, since: oldest, until: newest), &output)
  }

  /// A slice's request whose range ended: its end was reported, so nothing more arrives for it; a CLOSED in it counts
  /// for the slice's back-off.
  mutating func lateSliceFinished(_ relay: RelayURL, _ id: RequestID, _ outcome: RequestOutcome) {
    guard let late = endSlices.lateRequests.removeValue(forKey: id), late.relay == relay else { return }
    if outcome.ends.contains(where: { if case .closed = $0 { true } else { false } }) {
      noteSliceRefusal(relay, fills: late.fills, limit: nil)
    }
  }

  /// The relay closed or rate-limited a request of the slices' fills: the slice still running notes it for its
  /// back-off; for one that already ended, the relay backs off at once.
  mutating func noteSliceRefusal(_ relay: RelayURL, fills: [Int], limit: RateLimit?) {
    let running = fills.filter(sliceFills.contains)
    guard running.isEmpty else {
      if let limit {
        gapStops.noteRateLimit(limit, relay: relay, fills: running)
      } else {
        gapStops.noteClosed(relay: relay, fills: running)
      }
      return
    }
    backOff(relay, relayDelay: limit?.relayDelay)
  }

  /// The relay's session is gone with the requests it held: no end is reported for them.
  mutating func forgetLateRequests(on relay: RelayURL) {
    endSlices.lateRequests = endSlices.lateRequests.filter { $0.value.relay != relay }
  }

  /// A report for a request: the slices' fills it pages for, while it is out or after its slice's range ended.
  func sliceFills(of id: RequestID, on relay: RelayURL) -> [Int] {
    if case .page(let rangeID, _)? = owners[id], let range = ranges[rangeID], range.relay == relay {
      return range.fills.filter(sliceFills.contains)
    }
    guard owners[id] == nil, let late = endSlices.lateRequests[id], late.relay == relay else { return [] }
    return late.fills
  }

  // MARK: - Streams

  /// A slice is about to send on the relay: the one starting now (`handoff`), or one waiting for the running one (or
  /// for a resume) on a path that may page. A stream that would take every slot waits for it, so between two queued
  /// slices a one-slot relay's stream is not sent only to be cancelled, whichever relay of the running slice ends last.
  func slicesWaitForSlots(_ relay: RelayURL) -> Bool {
    if endSlices.handoff.contains(relay) { return true }
    guard !endSlices.waiting.isEmpty, pathAvailable, foreground, !resumeRuns else { return false }
    return sliceRelays.contains(relay)
  }

  /// The relay's stream waited only for a slice about to send (`slicesWaitForSlots`).
  mutating func noteStreamHeldForSlices(_ relay: RelayURL) {
    endSlices.heldStreams.insert(relay)
  }

  /// The streams held for a slice go out once no slice is about to send there: one that sent nothing there releases
  /// them, one that sent holds them until its last piece there, like any range.
  mutating func releaseHeldStreams(_ output: inout [SyncCommand]) {
    let held = endSlices.heldStreams
    endSlices.heldStreams = []
    for relay in held.sorted() { liveAfterRanges(relay, &output) }
  }
}

/// A slice's page request its pager asked for, waiting for another load on its relay (`SyncMachine.sliceRequestWaits`).
struct WaitingFetch: Hashable, Sendable {
  let piece: Int
  let filter: Filter
}
