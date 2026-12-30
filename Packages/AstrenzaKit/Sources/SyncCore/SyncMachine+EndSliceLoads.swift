import AstrenzaCore
import NostrKit
import RelayCore

// A slice of the end beside other work (decision 0002, "End slices"). It never waits beside it, and never makes it
// wait: when a load the user asked for (a pull or a resume, a tapped gap, a profile) or a retention starts on a relay
// the slice needs, or runs or is queued there when the slice would send, the slice stops, keeping what its answered
// pages proved, and ends busy. It stops the same way when the path turns costly; the relays it is about to page hold
// their streams back, and what arrives for its requests after its range ended still reaches it.
extension SyncMachine {
  // MARK: - Stops

  /// Mobile data mode or Low Data Mode turned on or off: one replan under the other budget, after the stop of the slices
  /// it makes costly, so a slice the replan would leave fewer relays is stopped, not answered by the parts left.
  mutating func mobileDataChanged(_ on: Bool, savesData: Bool, _ output: inout [SyncCommand]) {
    guard on != mobileData || savesData != reach.savesData else { return }
    (mobileData, reach.savesData) = (on, savesData)
    stopSlicesThatMayNotGoOn(&output)
    if account != nil { apply(replan(), &output) }
  }

  /// A running slice goes on only while nothing it must give way to runs: an untapped one stops once the path is costly
  /// or mobile data mode is on, any one once other work runs or waits on a relay it still has work on (`busy(for:)`,
  /// `relaysLeft(of:)`). Not on every relay it asked: where its part ended, a one-slot relay's stream goes out again,
  /// and the page for the seconds it was away would stop the slice everywhere else. Run before a replan, so the slice
  /// is stopped, not answered by the parts the new plan leaves it.
  mutating func stopSlicesThatMayNotGoOn(_ output: inout [SyncCommand]) {
    for running in endSlices.running where running.stoppedFor == nil && isFilling(running.fill) {
      if let wait = costWait(for: running) {
        stopSlice(running.fill, for: wait, &output)
      } else if busy(for: relaysLeft(of: running.fill)) {
        stopSlice(running.fill, for: .busy, &output)
      }
    }
  }

  /// The relays where the fill still pages, holds a piece for retention or has one waiting.
  private func relaysLeft(of fill: Int) -> Set<RelayURL> {
    Set(ranges.values.filter { $0.fills.contains(fill) }.map(\.relay))
      .union(held.filter { $0.fills.contains(fill) }.map(\.relay))
      .union(fillQueues.values.filter { !$0.waiting.isEmpty && $0.fills.contains(fill) }.map(\.relay))
  }

  /// Stops slice fill `fill` for `wait`: its ranges end keeping what their answered pages proved, its held pieces and
  /// waiting pieces ask nothing, and it waits (`finishSlice`). A range or held piece it shares with another fill pages on
  /// for that one.
  mutating func stopSlice(_ fill: Int, for wait: EndWait, _ output: inout [SyncCommand]) {
    for index in endSlices.running.indices where endSlices.running[index].fill == fill {
      endSlices.running[index].stoppedFor = wait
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

  // MARK: - Other work first

  /// Fills that belong only to slices of the end (none: not a slice's).
  func onlySlices(_ fills: [Int]) -> Bool {
    let slices = sliceFills
    return !fills.isEmpty && !slices.isEmpty && fills.allSatisfy(slices.contains)
  }

  /// The range pages only for slices of the end.
  func pagesOnlyForSlices(_ range: SyncRange) -> Bool {
    onlySlices(range.fills)
  }

  /// A slice may not page on these relays now: a retention is asked for or runs (it waits for every range to end, and
  /// the loads asked meanwhile wait for it), or a load the user asked for has a request out, queued or held on one of
  /// them: a resume (a pull, a return, a relay that connected), a gap the user loads, a profile's query. Neither the
  /// slices' own fills nor the automatic backfill count: a slice stops the backfill when it starts.
  func busy(for relays: Set<RelayURL>) -> Bool {
    guard keeps(.sliceWaitsBesideOtherWork) else { return false }
    guard retention == .idle else { return true }
    let automatic = sliceFills.union(backfill?.fill.map { [$0] } ?? [])
    let asked = { (fills: [Int]) in fills.isEmpty || !fills.allSatisfy(automatic.contains) }
    return ranges.values.contains { relays.contains($0.relay) && asked($0.fills) }
      || relays.contains { !queries.ranges(on: $0).isEmpty }
      || resumeQueue.contains(where: relays.contains)
      || fillQueues.values.contains { relays.contains($0.relay) && !$0.waiting.isEmpty && asked($0.fills) }
      || held.contains { relays.contains($0.relay) && asked($0.fills) }
  }

  /// A slice's page request is about to go out on the range's relay: it goes only while the relay is out of back-off
  /// (a refusal learned after the slice started counts) and no other work keeps the slice from paging. Otherwise the
  /// range ends there, keeping what its answered pages proved; other work stops the whole slice (`busy`).
  mutating func sliceMayNotSend(_ id: Int, _ output: inout [SyncCommand]) -> Bool {
    guard let range = ranges[id], pagesOnlyForSlices(range) else { return false }
    if busy(for: [range.relay]) {
      for fill in range.fills { stopSlice(fill, for: .busy, &output) }
      return true
    }
    guard keeps(.endIgnoresBackoff), endSlices.backsOff(range.relay, at: now) else { return false }
    end(id, .stopped(.backfillStopped), &output)
    return true
  }

  // MARK: - Reports after a range ended

  /// A slice's range ended with this request out (`end` cancels it): what still arrives for it, until its end is
  /// reported, belongs to the slice (`lateRequests`).
  mutating func keepLateReports(of range: SyncRange, _ request: RequestID) {
    let fills = range.fills.filter(sliceFills.contains)
    guard keeps(.lateReportDropped), !fills.isEmpty else { return }
    endSlices.lateRequests[request] = LateSliceRequest(relay: range.relay, fills: fills)
  }

  /// A slice's request whose range ended: its end was reported, so nothing more arrives for it; a CLOSED in it counts
  /// for the slice's back-off.
  mutating func lateSliceFinished(_ relay: RelayURL, _ id: RequestID, _ outcome: RequestOutcome) {
    guard let late = endSlices.lateRequests[id], late.relay == relay else { return }
    if outcome.ends.contains(where: { if case .closed = $0 { true } else { false } }) {
      noteSliceRefusal(id, on: relay, limit: nil)
    }
    endSlices.lateRequests[id] = nil
  }

  /// The relay closed or rate-limited request `id` of the slices' fills: the slice still running notes it for its
  /// back-off; for one that already ended, the relay backs off at once, once per request (a CLOSED the transport sent
  /// again and the end that reports it are one refusal).
  mutating func noteSliceRefusal(_ id: RequestID, on relay: RelayURL, limit: RateLimit?) {
    let fills = sliceFills(of: id, on: relay)
    let running = fills.filter(sliceFills.contains)
    guard running.isEmpty else {
      if let limit {
        gapStops.noteRateLimit(limit, relay: relay, fills: running)
      } else {
        gapStops.noteClosed(relay: relay, fills: running)
      }
      return
    }
    guard !fills.isEmpty, endSlices.lateRequests[id]?.refused == false else { return }
    endSlices.lateRequests[id]?.refused = true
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

  /// A slice is about to send on the relay: the one starting now (`handoff`), or one waiting for the running one on a
  /// path that may page, while no resume runs (it would end busy). A stream that would take every slot waits for it, so between two queued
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
