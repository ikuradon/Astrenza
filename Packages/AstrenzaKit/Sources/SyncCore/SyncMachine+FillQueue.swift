import AstrenzaCore
import NostrKit
import RelayCore

// The per-relay queue of a gap fill's pieces (decision 0002, "Gap load"): one planned REQ per relay at a time across
// the fill, one page count and one time limit per relay per fill.
extension SyncMachine {
  /// Queues the fill's pieces on their relay (in `order`) and starts the first. The same pieces asked for again while the
  /// queue of an earlier fill waits for retention page once, for both fills, over the coverage both read: a stretch
  /// is skipped only where it is covered for each.
  mutating func queueFill(
    _ plans: [RangePlan], fill: Int, over basis: FillCoverage, order: GapPieces.Order, _ output: inout [SyncCommand]
  ) {
    guard let relay = plans.first?.relay else { return }
    if let id = fillQueues.keys.sorted().first(where: { fillQueues[$0].map { waits($0, as: plans) } ?? false }) {
      fillQueues[id]?.fills.append(fill)
      if fillQueues[id]?.bases.contains(basis) == false { fillQueues[id]?.bases.append(basis) }
      for index in held.indices where held[index].queue == id { held[index].fills.append(fill) }
      return
    }
    nextQueue += 1
    fillQueues[nextQueue] = FillQueue(
      id: nextQueue, relay: relay, fills: [fill], bases: [basis], order: order, waiting: plans)
    // Planned from the coverage of this moment: nothing to check again.
    startNextPiece(of: nextQueue, checked: true, &output)
  }

  /// The queue never paged and would page these pieces: its first piece waits for retention.
  private func waits(_ queue: FillQueue, as plans: [RangePlan]) -> Bool {
    guard !queue.started, let first = held.first(where: { $0.queue == queue.id }) else { return false }
    let pieces = [first] + queue.waiting
    return pieces.count == plans.count && zip(pieces, plans).allSatisfy { $0.pages(as: $1) }
  }

  /// A range of the queue pages, or waits for retention.
  func queueRuns(_ id: Int) -> Bool {
    ranges.values.contains { $0.queue == id } || held.contains { $0.queue == id }
  }

  /// The relay has fill pieces waiting for the one running there, or a fill's piece held for retention (whichever fill's,
  /// a piece paged again under a new pager included): each starts on the relay later, until it starts or is skipped or
  /// dropped.
  func queueWaits(on relay: RelayURL) -> Bool {
    fillQueues.values.contains { $0.relay == relay && !$0.waiting.isEmpty }
      || held.contains { $0.relay == relay && $0.purpose == .gap }
  }

  /// Starts the queue's next piece with what the fill has left on the relay (`pages`, `deadline`; nil: the config's,
  /// from when the piece starts). Unless the pieces were just planned (`checked`), each is first cut again on the
  /// fill's coverage now (`recut`): a resume, a live piece or another fill may have covered part of it since it was
  /// queued. A piece nothing is missing in any more is skipped; when none is left, the relay's part of the fill
  /// completed. A queue whose piece cannot start (its relay cannot serve) ends.
  private mutating func startNextPiece(
    of id: Int, pages: Int? = nil, deadline: Instant? = nil, checked: Bool = false, _ output: inout [SyncCommand]
  ) {
    guard var queue = fillQueues[id] else { return }
    var next: RangePlan?
    while next == nil, !queue.waiting.isEmpty {
      let waiting = queue.waiting.removeFirst()
      guard !checked else {
        next = waiting
        continue
      }
      var pieces = recut(waiting, in: queue)
      guard !pieces.isEmpty else { continue }
      next = pieces.removeFirst()
      queue.waiting.insert(contentsOf: pieces, at: 0)
    }
    fillQueues[id] = queue
    guard var plan = next else {
      queueEnded(id, .complete, &output)
      return
    }
    plan.fills = queue.fills
    plan.queue = id
    plan.maxPages = pages
    plan.deadline = deadline
    fillQueues[id] = queue
    startRange(plan, &output)
    if fillQueues[id] != nil, !queueRuns(id) { fillQueues[id] = nil }
  }

  /// A range of a queue ended (and was not paged again under a new pager): a piece that completed starts the next with
  /// the pages and the time the fill has left there; any other end, and a page count used up, stop the queue, and the
  /// pieces after it ask nothing and claim nothing (their authors stay gaps). The relay's part of the fill ends with
  /// the queue, and the live stream that waited for the pieces goes out once, after the last.
  mutating func pieceEnded(_ range: SyncRange, _ how: RangeEnd, _ output: inout [SyncCommand]) {
    guard let id = range.queue, let queue = fillQueues[id], !queueRuns(id) else { return }
    let left = range.maxPages - range.pager.pagesSent
    var perPiece = false
    #if DEBUG
      perPiece = fillMutant == .pieceBudgetPerPiece
    #endif
    switch how {
    case .completed where queue.waiting.isEmpty:
      queueEnded(id, .complete, &output)
    case .completed where left <= 0 && !perPiece:
      guard queue.waiting.contains(where: { !recut($0, in: queue).isEmpty }) else {
        // What is left was covered meanwhile: nothing was cut.
        return queueEnded(id, .complete, &output)
      }
      // The count is spent: the next pieces stay gaps for the next tap.
      gapStops.append(.stalled(.pageBudget), fills: queue.fills)
      queueEnded(id, .cutByBudget, &output)
    case .completed:
      startNextPiece(of: id, pages: perPiece ? nil : left, deadline: perPiece ? nil : range.deadline, &output)
      if fillQueues[id] == nil { liveAfterRanges(range.relay, &output) }
    case .stalled(.pageBudget) where perPiece && !queue.waiting.isEmpty:
      startNextPiece(of: id, &output)
      if fillQueues[id] == nil { liveAfterRanges(range.relay, &output) }
    case .stalled(let stall): queueEnded(id, GapRelayEnd(.stalled(stall)), &output)
    case .stopped(let stop): queueEnded(id, GapRelayEnd(stop), &output)
    }
  }

  private mutating func queueEnded(_ id: Int, _ end: GapRelayEnd, _ output: inout [SyncCommand]) {
    guard let queue = fillQueues.removeValue(forKey: id) else { return }
    gapStops.noteEnd(end, relay: queue.relay, fills: queue.fills)
    liveAfterRanges(queue.relay, &output)
  }

  /// What each author still misses of `range` on `relay`, on every coverage basis of the fill (`FillQueue.bases`).
  func missing(
    _ authors: [PublicKey], in range: ClosedRange<Int64>, on relay: RelayURL, over queue: FillQueue
  ) -> [(author: PublicKey, ranges: [ClosedRange<Int64>])] {
    let snapshots = queue.bases.map(fillCoverage)
    return authors.map { author in
      (
        author: author,
        ranges: ClosedRange<Int64>.merged(
          snapshots.flatMap { GapReport.subtract($0.covered(author, on: relay), from: range) })
      )
    }
  }

  /// The piece cut again where the set of its authors still missing on its relay changes, over the coverage the queue
  /// pages over now (`bases`; a stretch counts as covered only where every basis covers it), as `GapPieces` planned it:
  /// each part names only the authors missing over all of it, in the queue's order. Empty when nothing in it is
  /// missing any more. The first part keeps what the fill has left on the relay (`maxPages`, `deadline`); the others
  /// get it when they start.
  func recut(_ plan: RangePlan, in queue: FillQueue) -> [RangePlan] {
    let range = plan.since...plan.until
    let missing = missing(plan.authors, in: range, on: plan.relay, over: queue)
    let pieces = GapPieces.pieces(of: range, on: plan.relay, missing: missing)
    let ordered = queue.order == .oldestFirst ? pieces : pieces.reversed()
    return ordered.enumerated().map { index, piece in
      var part = plan
      part.authors = piece.authors
      part.since = piece.range.lowerBound
      part.until = piece.range.upperBound
      if index > 0 {
        part.maxPages = nil
        part.deadline = nil
      }
      return part
    }
  }

  /// Planned work of a fill that starts now, not as planned: a piece held for retention, or a range paged again under
  /// a new pager (its session was replaced, its relay's limits changed). It is cut again on the fill's coverage now
  /// (`recut`), like a waiting piece: its first part starts with what the fill has left on the relay, the others go to
  /// the front of the queue, and when nothing in it is missing any more the queue's next piece starts instead.
  mutating func startPlanned(_ plan: RangePlan, restarts: Int = 0, _ output: inout [SyncCommand]) {
    guard plan.purpose == .gap, let id = plan.queue, let queue = fillQueues[id] else {
      return startRange(plan, restarts: restarts, &output)
    }
    var pieces = recut(plan, in: queue)
    guard !pieces.isEmpty else {
      startNextPiece(of: id, pages: plan.maxPages, deadline: plan.deadline, &output)
      if fillQueues[id] == nil { liveAfterRanges(plan.relay, &output) }
      return
    }
    let first = pieces.removeFirst()
    fillQueues[id]?.waiting.insert(contentsOf: pieces, at: 0)
    startRange(first, restarts: restarts, &output)
  }

  /// A held piece of a queue was dropped: the queue ends with it. True when it ended a queue.
  mutating func heldPieceDropped(_ plan: RangePlan, _ stop: RangeStop) -> Bool {
    guard let id = plan.queue, let queue = fillQueues.removeValue(forKey: id) else { return false }
    gapStops.noteEnd(GapRelayEnd(stop), relay: queue.relay, fills: queue.fills)
    return true
  }

  /// The relay closed a page request of a fill's piece `rate-limited`. The transport sends it again after the wait and
  /// the piece goes on, so the relay's end may still be complete or cut by time: the fills' stop log keeps the limit
  /// beside it (`GapStopLog.rateLimits(of:)`), for a rule that backs off a relay that rate-limits.
  mutating func pageRateLimited(_ relay: RelayURL, _ id: RequestID, _ limit: RateLimit) {
    guard case .page(let rangeID, _)? = owners[id], let range = ranges[rangeID], range.relay == relay,
      range.purpose == .gap
    else {
      let late = sliceFills(of: id, on: relay)
      if !late.isEmpty { noteSliceRefusal(relay, fills: late, limit: limit) }
      return
    }
    gapStops.noteRateLimit(limit, relay: relay, fills: range.fills)
  }

  /// The relay closed a chunk of a slice's page request and the transport sends it again: only the slices' back-off
  /// reads it (`GapStopLog.closes(of:)`), which a CLOSED starts whatever came after it. Nothing else changes: not the
  /// live coverage, not a resume, not the backfill.
  mutating func pageClosed(_ relay: RelayURL, _ id: RequestID) {
    let fills = sliceFills(of: id, on: relay)
    guard !fills.isEmpty else { return }
    noteSliceRefusal(relay, fills: fills, limit: nil)
  }

  /// Fill `fill` no longer pages through the queues it shares with another fill.
  mutating func leaveQueues(_ fill: Int) {
    for id in fillQueues.keys.sorted() where (fillQueues[id]?.fills.count ?? 0) > 1 {
      fillQueues[id]?.fills.removeAll { $0 == fill }
    }
  }
}

/// The pieces one gap fill pages on one relay, one after another (decision 0002, "Gap load"): one planned REQ on the
/// relay at a time, one page count and one time limit for all of them. A piece that does not complete stops the ones
/// after it, which ask nothing and claim nothing.
struct FillQueue: Hashable, Sendable {
  let id: Int
  let relay: RelayURL
  var fills: [Int]
  /// The coverage the fills page over: their waiting pieces are cut again on it when they go out. Two when a fill joined
  /// a queue planned over the other.
  var bases: [FillCoverage]
  /// The order its pieces page in.
  let order: GapPieces.Order
  /// The pieces not started yet, in the order they page.
  var waiting: [RangePlan]
  /// A piece of the queue paged (or waits for retention): a later fill asking for the same pieces pages its own.
  var started = false
}

/// The coverage a gap fill pages over. A fill the user asked for pages over the confirmed coverage with each open live
/// stream's time counted (`homeGaps`), so a write that failed is asked again; the automatic backfill over the coverage
/// asked to be recorded, so it does not fetch again what a resume just paged (decision 0002, "Backfill after an
/// absence").
enum FillCoverage: Hashable, Sendable {
  case confirmed
  case asked
}
