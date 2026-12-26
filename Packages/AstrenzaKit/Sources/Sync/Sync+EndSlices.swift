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
    await loadOlder(EndSliceRequest(through: through, span: span, tapped: tapped), below: below, in: .home)
  }

  func loadOlder(_ request: EndSliceRequest, below: TimelineCursor?, in lane: SyncLane) async -> EndSliceResult {
    let stoppedResult = EndSliceResult(slice: request.slice(unixNow: unixNow), outcome: .syncStopped)
    guard var result = await endSlice(request, in: lane) else { return stoppedResult }
    while result.outcome == .waiting(.busy), machine(lane)?.resumeRuns == true {
      while runs(lane), machine(lane)?.resumeRuns == true {
        await withCheckedContinuation { refreshWaiters.append($0) }
      }
      guard let again = await endSlice(request, in: lane) else { return stoppedResult }
      result = again
    }
    result.mark = await writer.markRefreshEnded()
    // The sync may have stopped while the mark was written: its slice says nothing then.
    guard runs(lane) else { return stoppedResult }
    result.posts = storedPosts(in: result.slice, below: below, of: lane)
    return result
  }

  /// Asks the machine for the slice once and waits for its end; nil when the sync stopped meanwhile.
  private func endSlice(_ request: EndSliceRequest, in lane: SyncLane) async -> EndSliceResult? {
    guard runs(lane) else { return nil }
    changeCalls(lane) { $0.endSlices.asked += 1 }
    let asked = calls(lane).endSlices.asked
    await enqueue(lane.work(.loadOlder(request)))
    while runs(lane), endSliceResult(asked, in: lane) == nil {
      await withCheckedContinuation { refreshWaiters.append($0) }
    }
    guard let machine = machine(lane), let result = endSliceResult(asked, in: lane),
      let number = calls(lane).endSlices.numbers[asked]
    else { return nil }
    changeCalls(lane) { $0.endSlices.numbers[asked] = nil }
    let settled = machine.settled(result)
    await enqueue(lane.work(.endSliceTaken(number)))
    return settled
  }

  /// The machine's result of slice call `asked`, once it was handled and the slice ended.
  private func endSliceResult(_ asked: Int, in lane: SyncLane) -> EndSliceResult? {
    let calls = calls(lane).endSlices
    guard calls.handled >= asked, let number = calls.numbers[asked] else { return nil }
    return machine(lane)?.endSlices.results[number]
  }

  /// The posts (notes and reposts) of the timeline the store holds in the seconds strictly below `below`, up to
  /// `EndLoader.fewPosts`.
  private func storedPosts(in seconds: ClosedRange<Int64>, below: TimelineCursor?, of lane: SyncLane) -> Int {
    var count = 0
    var filters = storedPostFilters(lane)[...]
    let seenOn = lane == .home ? [] : side?.subject.seenOn ?? []
    while count < EndLoader.fewPosts, var filter = filters.popFirst() {
      (filter.since, filter.until) = (seconds.lowerBound, seconds.upperBound)
      guard seenOn.isEmpty else {
        let posts = try? store.timelinePage(
          matching: SentFilter(filter, by: seenOn, for: TimelineSearch(filter, of: account)), from: below,
          direction: .older, inclusive: false,
          limit: EndLoader.fewPosts)
        return posts?.count ?? 0
      }
      count +=
        (try? store.timelineCount(
          matching: filter, between: TimelineRange(upper: below), newerThan: nil, unreadRange: nil,
          cap: EndLoader.fewPosts - count)) ?? 0
    }
    return count
  }

  /// The timeline's posts, its people a part at a time.
  private func storedPostFilters(_ lane: SyncLane) -> [Filter] {
    let subject = lane == .home ? .home(of: account) : side?.subject
    guard let subject, machine(lane) != nil else { return [] }
    if let asked = subject.asked { return [asked] }
    let authors = (lane == .home ? discoveryResult : side?.result)?.homeAuthors ?? []
    let size = max(1, environment.knownListChunk)
    return stride(from: 0, to: authors.count, by: size).map {
      subject.filter(authors: Array(authors[$0..<min($0 + size, authors.count)]))
    }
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
