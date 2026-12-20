import AstrenzaCore
import NostrKit
import RelayCore

// A slice of the end beside the other loads (decision 0002, "End slices"): it stops when the path turns costly, it gives
// way on a relay to every other load there (a resume, a gap the user loads, a query), and the relays it is about to page
// hold their streams back so a one-slot relay's stream is not sent only to be cancelled.
extension SyncMachine {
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

  // MARK: - Giving way to other loads

  /// The range pages only for slices of the end.
  func pagesOnlyForSlices(_ range: SyncRange) -> Bool {
    guard !range.fills.isEmpty, !endSlices.running.isEmpty else { return false }
    let slices = sliceFills
    return range.fills.allSatisfy(slices.contains)
  }

  /// Another load runs on the relay: a resume, a gap the user loads or a query. A slice's request waits for it.
  func otherLoads(on relay: RelayURL, besides id: Int) -> Bool {
    ranges.values.contains { $0.relay == relay && $0.id != id && !pagesOnlyForSlices($0) }
      || !queries.ranges(on: relay).isEmpty
  }

  /// A slice's range is about to send a request while another load runs on its relay: the request waits
  /// (`sendDeferred`), so the relay never has the slice's request out beside another load's, which goes first.
  mutating func sliceRequestWaits(_ id: Int, piece: Int, _ filter: Filter) -> Bool {
    guard keeps(.sliceIgnoresOtherLoads), let range = ranges[id], pagesOnlyForSlices(range),
      otherLoads(on: range.relay, besides: id)
    else { return false }
    ranges[id]?.deferred.append(DeferredFetch(piece: piece, filter: filter))
    return true
  }

  /// Another load sends a request on the relay: a slice's request out there is cancelled and waits to be sent again
  /// after that load (`sendDeferred`). Its pager still waits for the answer, so nothing it proved is lost, and the
  /// request sent again is checked again against the coverage then.
  mutating func slicesGiveWay(on relay: RelayURL, _ output: inout [SyncCommand]) {
    guard keeps(.sliceIgnoresOtherLoads), !endSlices.running.isEmpty else { return }
    for id in ranges.keys.sorted() {
      guard let range = ranges[id], range.relay == relay, pagesOnlyForSlices(range), !range.outstanding.isEmpty
      else { continue }
      for request in range.outstanding.keys.sorted(by: { $0.description < $1.description }) {
        guard let piece = range.outstanding[request], let filter = range.sentFilters[request] else { continue }
        owners[request] = nil
        pageEvents[request] = nil
        ranges[id]?.outstanding[request] = nil
        ranges[id]?.sentFilters[request] = nil
        ranges[id]?.deferred.append(DeferredFetch(piece: piece, filter: filter))
        output.append(.cancel(relay, request))
      }
    }
  }

  /// Sends the slices' requests that waited, on every relay no other load runs on now, through the same checks as any
  /// request: the fill's time, the recheck of the coverage.
  mutating func sendDeferred(_ output: inout [SyncCommand]) {
    for id in ranges.keys.sorted() {
      guard let range = ranges[id], !range.deferred.isEmpty, !otherLoads(on: range.relay, besides: id) else { continue }
      ranges[id]?.deferred = []
      dispatch(id, range.deferred.map { .fetch(piece: $0.piece, $0.filter) }[...], &output)
    }
  }

  // MARK: - Streams

  /// A slice is about to send on the relay: the one starting now (`handoff`), or the next waiting one once nothing holds
  /// it (no slice still paging, no resume) on a path that may page. A stream that would take every slot waits for it.
  func slicesWaitForSlots(_ relay: RelayURL) -> Bool {
    if endSlices.handoff.contains(relay) { return true }
    guard !endSlices.waiting.isEmpty, pathAvailable, foreground, !resumeRuns,
      !endSlices.running.contains(where: { isFilling($0.fill) })
    else { return false }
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

/// A slice's page request that waits for another load on its relay (`SyncMachine.sliceRequestWaits`).
struct DeferredFetch: Hashable, Sendable {
  let piece: Int
  let filter: Filter
}
