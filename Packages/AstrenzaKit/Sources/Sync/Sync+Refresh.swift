import NostrKit
import RelayCore
import SyncCore

// Pull-to-refresh (decision 0002, M2b-6b part 2) and a gap row's load (UX-3): the resume or the fill, and waiting
// for it to end.
extension Sync {
  /// Every route fetches its newest page (S2).
  public func resume() async { await resume(.home) }

  private func resume(_ lane: SyncLane) async {
    guard runs(lane) else { return }
    changeCalls(lane) { $0.resumesAsked += 1 }
    await enqueue(lane.work(.resume))
  }

  /// Pull-to-refresh: `resume()`, then returns once that resume has ended (`state.resuming` is false after it was
  /// handled): every relay paged its newest pages, or paging is held (no path, the background), or the sync stopped.
  /// Before it returns, every `storedEvents()` subscriber gets an empty batch after the batches the resume stored
  /// (`StoreWriter.markRefreshEnded`): a timeline reads up to it to have them all. Returns that mark's number
  /// (`storedEventsCountingMarks()`). It also starts a background discovery when the last one finished more than 15
  /// minutes ago (`discoverIfDue`), and does not wait for it. A relay the app connected to too often lately is
  /// connected to all the same.
  @discardableResult func refresh() async -> Int { await refresh(.home) }

  func refresh(_ lane: SyncLane) async -> Int {
    await retryAuth()
    await pool.passFloor()
    await enqueue(.discoveryStep(lane == .home ? .ifDue : .personIfDue))
    await resume(lane)
    let asked = calls(lane).resumesAsked
    while runs(lane), calls(lane).resumesHandled < asked || state(lane).resuming {
      await withCheckedContinuation { refreshWaiters.append($0) }
    }
    return await writer.markRefreshEnded()
  }

  /// `refresh()` as it goes on: an element each time a relay answered for its newest page, whose events are stored by
  /// then, with all that did since the call. A relay is asked for groups of authors, and has answered with the last of
  /// them. The stream ends once the resume has; nobody has to read it so far, and the resume goes on without a reader.
  public func pull() -> AsyncStream<RelayAnswers> { pull(.home) }

  func pull(_ lane: SyncLane) -> AsyncStream<RelayAnswers> {
    let (stream, listener) = AsyncStream.makeStream(of: RelayAnswers.self)
    var number = 0
    changeCalls(lane) {
      $0.lastPull += 1
      number = $0.lastPull
      $0.pulls[number] = (listener, RelayAnswers())
    }
    Task {
      _ = await refresh(lane)
      listener.finish()
      changeCalls(lane) { $0.pulls[number] = nil }
    }
    return stream
  }

  /// A relay's newest page came to its end, by an answer or without one.
  func pullsHear(_ lane: SyncLane, _ relay: RelayURL, answers: Bool) {
    guard !calls(lane).pulls.isEmpty else { return }
    let resuming = machine(lane)?.resumingRelays ?? []
    let isThere = answers && !resuming.contains(relay)
    changeCalls(lane) { calls in
      for number in calls.pulls.keys {
        calls.pulls[number]?.heard.join(RelayAnswers(asked: resuming.union([relay]), answered: isThere ? [relay] : []))
        if answers, let pull = calls.pulls[number] { pull.listener.yield(pull.heard) }
      }
    }
  }

  /// Marks the end of what is stored so far, as `refresh()` does at its end: the mark's number.
  public func markStored() async -> Int { await writer.markRefreshEnded() }

  /// The user tapped a gap row (UX-3): pages the range's missing pieces from `end` (`SyncInput.fillGap`), then returns
  /// once that fill has ended (`SyncMachine.isFilling` is false for its number after it was handled), with how its own
  /// ranges stopped before they completed, what it asked for and whether a relay's budget or time cut it: another fill
  /// running at the same time neither holds nor fails it. Paging held (no path, the background) ends it at once with
  /// that pause. Like `refresh()`, every `storedEvents()` subscriber gets an empty batch after the batches the fill
  /// stored before it returns, so the end is reported after what it stored.
  @discardableResult public func fillGap(_ range: ClosedRange<Int64>, end: GapEnd = .newer) async -> GapFillResult {
    await fillGap(range, end: end, in: .home)
  }

  func fillGap(_ range: ClosedRange<Int64>, end: GapEnd, in lane: SyncLane) async -> GapFillResult {
    changeCalls(lane) { $0.gapFillsAsked += 1 }
    let asked = calls(lane).gapFillsAsked
    await enqueue(lane.work(.fillGap(GapFillRequest(range, end: end))))
    while runs(lane), !gapFillEnded(asked, in: lane) {
      await withCheckedContinuation { refreshWaiters.append($0) }
    }
    let mark = await writer.markRefreshEnded()
    let fill = calls(lane).gapFillNumbers[asked]
    changeCalls(lane) { $0.gapFillNumbers[asked] = nil }
    let (log, state) = (machine(lane)?.gapStops, state(lane))
    return GapFillResult(
      stops: fill.flatMap { log?.stops(of: $0) } ?? [], gaps: state.gaps, mark: mark,
      asked: fill.flatMap { log?.asked(of: $0) }, cut: fill.map { log?.cut(of: $0) ?? false } ?? false,
      unreachable: state.unreachableGaps)
  }

  /// Gap fill call `asked` was handled, and the machine's fill it started no longer pages.
  private func gapFillEnded(_ asked: Int, in lane: SyncLane) -> Bool {
    let calls = calls(lane)
    guard calls.gapFillsHandled >= asked else { return false }
    guard let fill = calls.gapFillNumbers[asked] else { return true }
    return !(machine(lane)?.isFilling(fill) ?? false)
  }

  /// The authors of the home timeline (the follows discovery found, and the account), once discovery finished.
  public func homeAuthors() -> [PublicKey]? {
    discoveryResult?.homeAuthors
  }

  /// Each waiting `refresh()` checks again whether its resume has ended.
  func wakeRefreshWaiters() {
    let waiters = refreshWaiters
    refreshWaiters = []
    for waiter in waiters { waiter.resume() }
  }
}

/// How a gap fill (`Sync.fillGap`) ended (UX-3).
public struct GapFillResult: Hashable, Sendable {
  /// How the fill's ranges stopped before they completed, in order; empty when every one completed. A page budget
  /// (`.stalled(.pageBudget)`) only says more remains below what was loaded.
  public var stops: [RangeStop]
  /// The gaps after the fill (`SyncState.gaps` when it ended).
  public var gaps: [ClosedRange<Int64>]
  /// The number of the empty batch that marks the end of what the fill stored (`Sync.storedEventsCountingMarks()`).
  public var mark: Int
  /// What the fill asked for: the range up to now for the newer end, the slice for the older end; nil when it asked
  /// nothing (paging was held, or the range starts after now).
  public var asked: ClosedRange<Int64>?
  /// A relay stopped on its page budget or its time: more remains below what the fill brought there.
  public var cut: Bool
  /// The missing ranges of the authors listed as unreachable when it ended (`SyncState.unreachableGaps`).
  public var unreachable: [[ClosedRange<Int64>]]

  public init(
    stops: [RangeStop], gaps: [ClosedRange<Int64>], mark: Int = 0, asked: ClosedRange<Int64>? = nil, cut: Bool = false,
    unreachable: [[ClosedRange<Int64>]] = []
  ) {
    self.stops = stops
    self.gaps = gaps
    self.mark = mark
    self.asked = asked
    self.cut = cut
    self.unreachable = unreachable
  }

  /// The stop that failed the load (any stop but the page budget), for the gap row's reason.
  public var failure: RangeStop? {
    stops.first { $0 != .stalled(.pageBudget) }
  }
}

/// The events the store inserts from now on (`Sync.storedEvents()`), and the refresh marks sent before them: the n-th
/// empty batch of `events` is mark `marksBefore + n`.
public struct StoredEvents: Sendable {
  public let events: AsyncStream<[Event]>
  public let marksBefore: Int

  public init(events: AsyncStream<[Event]>, marksBefore: Int) {
    self.events = events
    self.marksBefore = marksBefore
  }
}
