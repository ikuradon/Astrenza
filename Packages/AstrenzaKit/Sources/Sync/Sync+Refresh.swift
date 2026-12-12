import NostrKit
import SyncCore

// Pull-to-refresh (decision 0002, M2b-6b part 2) and a gap row's load (UX-3): the resume or the fill, and waiting
// for it to end.
extension Sync {
  /// Every route fetches its newest page (S2).
  public func resume() async {
    guard !stopped else { return }
    resumesAsked += 1
    await enqueue(.sync(.resume))
  }

  /// Pull-to-refresh: `resume()`, then returns once that resume has ended (`state.resuming` is false after it was
  /// handled): every relay paged its newest pages, or paging is held (no path, the background), or the sync stopped.
  /// Before it returns, every `storedEvents()` subscriber gets an empty batch after the batches the resume stored
  /// (`StoreWriter.markRefreshEnded`): a timeline reads up to it to have them all. Returns that mark's number
  /// (`storedEventsCountingMarks()`). It also starts a background discovery when the last one finished more than 15
  /// minutes ago (`discoverIfDue`), and does not wait for it.
  @discardableResult public func refresh() async -> Int {
    await enqueue(.discoveryStep(.ifDue))
    await resume()
    let asked = resumesAsked
    while !stopped, resumesHandled < asked || state.resuming {
      await withCheckedContinuation { refreshWaiters.append($0) }
    }
    return await writer.markRefreshEnded()
  }

  /// The user tapped a gap row (UX-3): pages the range (`SyncInput.fillGap`), then returns once that fill has ended
  /// (`SyncMachine.isFilling` is false for its number after it was handled), with how its own ranges stopped before
  /// they completed: another fill running at the same time neither holds nor fails it. Paging held (no path, the
  /// background) ends it at once with that pause. Like `refresh()`, every `storedEvents()` subscriber gets an empty
  /// batch after the batches the fill stored before it returns.
  @discardableResult public func fillGap(_ range: ClosedRange<Int64>) async -> GapFillResult {
    gapFillsAsked += 1
    let asked = gapFillsAsked
    await enqueue(.sync(.fillGap(range)))
    while !stopped, !gapFillEnded(asked) {
      await withCheckedContinuation { refreshWaiters.append($0) }
    }
    let mark = await writer.markRefreshEnded()
    let fill = gapFillNumbers.removeValue(forKey: asked)
    return GapFillResult(stops: fill.flatMap { machine?.gapStops.stops(of: $0) } ?? [], gaps: state.gaps, mark: mark)
  }

  /// Gap fill call `asked` was handled, and the machine's fill it started no longer pages.
  private func gapFillEnded(_ asked: Int) -> Bool {
    guard gapFillsHandled >= asked else { return false }
    guard let fill = gapFillNumbers[asked] else { return true }
    return !(machine?.isFilling(fill) ?? false)
  }

  /// The authors of the home timeline (the follows discovery found), once discovery finished.
  public func homeAuthors() -> [PublicKey]? {
    discoveryResult?.follows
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

  public init(stops: [RangeStop], gaps: [ClosedRange<Int64>], mark: Int = 0) {
    self.stops = stops
    self.gaps = gaps
    self.mark = mark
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
