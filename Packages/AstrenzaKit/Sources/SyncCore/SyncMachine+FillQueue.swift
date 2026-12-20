import AstrenzaCore
import NostrKit
import RelayCore

// The per-relay queue of a gap fill's pieces (decision 0002, "Gap load"): one planned REQ per relay at a time across
// the fill, one page count and one time limit per relay per fill.
extension SyncMachine {
  /// Queues the fill's pieces on the relay and starts the first. The same pieces asked for again while the queue of an
  /// earlier fill waits for retention page once, for both fills.
  mutating func queueFill(_ plans: [RangePlan], on relay: RelayURL, fill: Int, _ output: inout [SyncCommand]) {
    guard !plans.isEmpty else { return }
    if let id = fillQueues.keys.sorted().first(where: { fillQueues[$0].map { waits($0, as: plans) } ?? false }) {
      fillQueues[id]?.fills.append(fill)
      for index in held.indices where held[index].queue == id { held[index].fills.append(fill) }
      return
    }
    nextQueue += 1
    fillQueues[nextQueue] = FillQueue(id: nextQueue, relay: relay, fills: [fill], waiting: plans)
    startNextPiece(of: nextQueue, &output)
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

  /// The relay has fill pieces waiting for the one running there.
  func queueWaits(on relay: RelayURL) -> Bool {
    fillQueues.values.contains { $0.relay == relay && !$0.waiting.isEmpty }
  }

  /// Starts the queue's next piece with what the fill has left on the relay (`pages`, `deadline`; nil: the config's,
  /// from when the piece starts). A queue whose piece cannot start (its relay cannot serve) ends.
  private mutating func startNextPiece(
    of id: Int, pages: Int? = nil, deadline: Instant? = nil, _ output: inout [SyncCommand]
  ) {
    guard var queue = fillQueues[id], !queue.waiting.isEmpty else {
      fillQueues[id] = nil
      return
    }
    var plan = queue.waiting.removeFirst()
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

  /// A held piece of a queue was dropped: the queue ends with it.
  mutating func heldPieceDropped(_ plan: RangePlan, _ stop: RangeStop) {
    guard let id = plan.queue, let queue = fillQueues.removeValue(forKey: id) else { return }
    gapStops.noteEnd(GapRelayEnd(stop), relay: queue.relay, fills: queue.fills)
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
  /// The pieces not started yet, in the order they page.
  var waiting: [RangePlan]
  /// A piece of the queue paged (or waits for retention): a later fill asking for the same pieces pages its own.
  var started = false
}
