import NostrKit
import RelayPool

// A look for news while the app is not in front (decision 0017): a sync of the account that only asks some relays, and
// may run beside the paused one whose screens are open.
extension Sync {
  /// For a sync that never discovers nor starts Home, before its first question: it takes the account's own relays from
  /// the stored list, or one of them that wants to know who is reading would not be told.
  public func knowOwnRelays() async { await updateOwnRelays() }

  /// Stops, and returns once all that came until then is stored, with the number of the mark after it
  /// (`storedEventsCountingMarks()`): whoever listens up to it has everything this sync stored.
  public func stopStored() async -> Int {
    await stop()
    await pool.stored()
    return await writer.markRefreshEnded()
  }

  /// Another sync of the account stored these. An event is new to the store only once, so no relay would ever bring
  /// them to the timelines of this one.
  public func tell(stored events: [Event]) async {
    guard !stopped else { return }
    await writer.tell(events)
  }
}
