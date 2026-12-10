import NostrKit

// Pull-to-refresh (decision 0002, M2b-6b part 2): the resume, and waiting for it to end.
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
  /// (`StoreWriter.markRefreshEnded`): a timeline reads up to it to have them all.
  public func refresh() async {
    await resume()
    let asked = resumesAsked
    while !stopped, resumesHandled < asked || state.resuming {
      await withCheckedContinuation { refreshWaiters.append($0) }
    }
    await writer.markRefreshEnded()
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
