import NostrKit
import StoreCore
import SyncCore

// The end of the home timeline: slices of time asked of the relays (decision 0002, "End slices").
extension Sync {
  /// Asks the relays for the slice `[through − span, through]` (`SyncInput.loadOlder`): its missing pieces, newest
  /// first, one planned REQ per relay at a time and never beside a load the user asked for or a retention (it ends
  /// busy then), within the end's guardrails (`SyncMachine.homeFloor`, `EndSlices`). One a running resume kept from
  /// paging is asked again once that resume ended: a resume is short, and it may be only the page a one-slot relay's
  /// stream needs after the last slice. Returns once the slice ended (or found it may not send now), after every
  /// `storedEvents()` subscriber got an empty batch behind what it stored, with the home posts the store holds inside it strictly below `below` (the
  /// lowest post the list shows: the first slice asks that post's second again, and neither it nor a post above it in
  /// that second counts), up to `EndLoader.fewPosts`. Its holes are those the confirmed coverage leaves once the writes
  /// of what it fetched settled (`SyncMachine.settled`). A slice still running when the sync stops returns
  /// `syncStopped`, which moves nothing.
  public func loadOlder(
    through: Int64, span: Int64, tapped: Bool = false, below: TimelineCursor? = nil
  ) async -> EndSliceResult {
    let request = EndSliceRequest(through: through, span: span, tapped: tapped)
    let stoppedResult = EndSliceResult(slice: request.slice(unixNow: unixNow), outcome: .syncStopped)
    guard var result = await endSlice(request) else { return stoppedResult }
    while result.outcome == .waiting(.busy), machine?.resumeRuns == true {
      while !stopped, machine?.resumeRuns == true {
        await withCheckedContinuation { refreshWaiters.append($0) }
      }
      guard let again = await endSlice(request) else { return stoppedResult }
      result = again
    }
    result.mark = await writer.markRefreshEnded()
    // The sync may have stopped while the mark was written: its slice says nothing then.
    guard !stopped else { return stoppedResult }
    result.posts = storedPosts(in: result.slice, below: below)
    return result
  }

  /// Asks the machine for the slice once and waits for its end; nil when the sync stopped meanwhile.
  private func endSlice(_ request: EndSliceRequest) async -> EndSliceResult? {
    guard !stopped else { return nil }
    endSliceCalls.asked += 1
    let asked = endSliceCalls.asked
    await enqueue(.sync(.loadOlder(request)))
    while !stopped, endSliceResult(asked) == nil {
      await withCheckedContinuation { refreshWaiters.append($0) }
    }
    guard !stopped, let machine, let result = endSliceResult(asked), let number = endSliceCalls.numbers[asked] else {
      return nil
    }
    endSliceCalls.numbers[asked] = nil
    let settled = machine.settled(result)
    await enqueue(.sync(.endSliceTaken(number)))
    return settled
  }

  /// The machine's result of slice call `asked`, once it was handled and the slice ended.
  private func endSliceResult(_ asked: Int) -> EndSliceResult? {
    guard endSliceCalls.handled >= asked, let number = endSliceCalls.numbers[asked] else { return nil }
    return machine?.endSlices.results[number]
  }

  /// The posts (notes and reposts) of Home's authors the store holds in the seconds strictly below `below`, up to
  /// `EndLoader.fewPosts`.
  private func storedPosts(in seconds: ClosedRange<Int64>, below: TimelineCursor?) -> Int {
    guard let machine, let discoveryResult else { return 0 }
    let kinds = machine.config.kinds.filter { $0 != 5 }
    var count = 0
    var authors = discoveryResult.homeAuthors[...]
    while !authors.isEmpty, count < EndLoader.fewPosts {
      let chunk = authors.prefix(max(1, environment.knownListChunk))
      authors = authors.dropFirst(chunk.count)
      let filter = Filter(
        authors: Array(chunk), kinds: kinds, since: seconds.lowerBound, until: seconds.upperBound)
      count +=
        (try? store.timelineCount(
          matching: filter, between: TimelineRange(upper: below), newerThan: nil, unreadRange: nil,
          cap: EndLoader.fewPosts - count)) ?? 0
    }
    return count
  }
}

/// The slices of the end asked for (`Sync.loadOlder`) and handled, in the order they were asked, and the machine's
/// number of each (`EndSlices.count`), by the call's number, until the call returns.
struct EndSliceCalls {
  var asked = 0
  private(set) var handled = 0
  var numbers: [Int: Int] = [:]

  mutating func noteHandled(_ number: Int?) {
    handled += 1
    if let number { numbers[handled] = number }
  }
}
