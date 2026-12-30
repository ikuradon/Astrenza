import AstrenzaCore
import NostrKit
import RelayCore
import Synchronization

/// The one `ConnectionLedger` of the app, which every pool asks before it connects: each account has a pool of its own,
/// each signer and wallet too, and a changed setting makes a new one. It has a clock of its own, since two pools'
/// instants say nothing to each other, and answers in the time of whoever asks.
public final class SharedConnectionLedger: Sendable {
  private let clock: any MonotonicClock
  private let ledger = Mutex(ConnectionLedger())

  public init(clock: any MonotonicClock = SystemMonotonicClock()) {
    self.clock = clock
  }

  /// `now` is the time of whoever asks, and so is the end of the hold.
  func begin(_ relay: RelayURL, rule: ConnectionLedger.Rule, now: Instant) -> ConnectionHold? {
    let here = clock.now
    return ledger.withLock { $0.begin(relay, rule: rule, now: here) }
      .map { ConnectionHold(until: now + ($0.until - here), reason: $0.reason) }
  }

  /// Whether nobody connects to the relay now.
  func isHeld(_ relay: RelayURL) -> Bool {
    let here = clock.now
    return ledger.withLock { $0.hold(on: relay, now: here) } != nil
  }

  func ended(_ relay: RelayURL, reached: Bool) {
    let here = clock.now
    ledger.withLock { $0.ended(relay, reached: reached, now: here) }
  }

  func refused(_ relay: RelayURL, retryAfter: Interval?, now: Instant) -> Instant {
    let here = clock.now
    return now + ledger.withLock { $0.refused(relay, retryAfter: retryAfter, now: here) }
  }

  func provedHealthy(_ relay: RelayURL) {
    ledger.withLock { $0.provedHealthy(relay) }
  }

  func pass(_ relay: RelayURL) -> Bool {
    let here = clock.now
    return ledger.withLock { $0.pass(relay, now: here) }
  }
}
