import RelayPool
import SyncCore

// The pool's stream reports and pongs for the home sync's live coverage, and what a relay says of itself.
extension Sync {
  /// What the live coverage reads (decision 0002, "Live coverage"): whether the home stream is served, and the relay's
  /// pongs, a sign its connection was open.
  func streamReport(_ event: PoolEvent) async {
    switch event {
    case .streamServed(let key, let id, let hints) where key.account == account:
      await feedSync(.streamServed(key.relay, id, hints))
    case .streamInterrupted(let key, let id, let reason) where key.account == account:
      await feedSync(.streamInterrupted(key.relay, id, reason))
    case .connection(let key, .pong) where key.account == account:
      await feedSync(.heard(key.relay))
    case .rateLimited(let key, let id, let limit) where key.account == account:
      await feedSync(.rateLimited(key.relay, id, limit))
    case .closedAndRetried(let key, let id, let reason) where key.account == account:
      await feedSync(.requestClosed(key.relay, id, reason))
    case .information(let relay, _): await informationCame(from: relay)
    default: await otherPoolEvent(event)
    }
  }
}
