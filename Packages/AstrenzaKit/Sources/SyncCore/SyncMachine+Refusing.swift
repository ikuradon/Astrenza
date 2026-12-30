import AstrenzaCore
import NostrKit
import RelayCore

// Relays that want fewer connections (decision 0002, "Connecting anew has a floor"). They say so themselves, so the plan
// does without them from the first time on, and nothing but the end of their wait brings them back: no path, no return to
// the front and no pull.
extension SyncMachine {
  /// The relays not to read now, whoever asks: degraded ones, and those that want fewer connections.
  public var unavailable: Set<RelayURL> { Set(degraded.keys).union(refusing.keys) }

  mutating func noteRefusal(_ relay: RelayURL, _ status: RelayStatus, _ output: inout [SyncCommand]) {
    if status.link == .open {
      guard refusing.removeValue(forKey: relay) != nil else { return }
      output.append(.cancelTimer(.refusing(relay)))
      scheduleReplan(&output)
      return
    }
    guard let hold = status.hold, hold.reason == .refused, hold.until > now, refusing[relay] != hold.until else {
      return
    }
    let isKnown = refusing[relay] != nil
    // Its people have nowhere else to go: it stays planned, and its session connects when the wait is over.
    guard isKnown || !wouldEmptyThePlan(without: relay) else { return }
    refusing[relay] = hold.until
    output.append(.scheduleTimer(.refusing(relay), at: hold.until))
    if !isKnown { scheduleReplan(&output) }
  }

  mutating func fired(_ timer: SyncTimer, _ output: inout [SyncCommand]) {
    switch timer {
    case .range(let id): if ranges[id] != nil { end(id, .stopped(.timeLimit), &output) }
    case .replan: batchedReplan(&output)
    case .degraded(let relay): cooldownEnded(relay, &output)
    case .refusing(let relay): if refusing.removeValue(forKey: relay) != nil { scheduleReplan(&output) }
    case .opening(let relay): gaveUpWaiting(for: relay, &output)
    case .query(let id): queryTimeLimit(id, &output)
    case .search(let relay): lookAtSearch(relay, &output)
    // For the daily look the step after every input looks at the time; nothing is late any more then.
    case .steady, .look: networkIsSteady(&output)
    }
  }

  // MARK: - Relays that cannot serve the account

  mutating func routeCannotServe(_ relay: RelayURL, reason: String, _ output: inout [SyncCommand]) {
    guard cannotServe[relay] == nil else { return }
    cannotServe[relay] = reason
    output.append(.report(.routeCannotServe(relay, reason: reason)))
    stopRelay(relay, .cannotServe, &output)
    // After the stream is given up: a query range ending first would send the stream that waited for it.
    stopQueryRanges(.cannotServe, on: relay, &output)
    // Before the start there is no plan to change: a plan published then would read as one with no relay.
    if account != nil { apply(replan(), &output) }
  }

  /// The relay can serve the account again: replanned with it, so its authors are read there (and are gaps until then).
  mutating func routeUsable(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard cannotServe.removeValue(forKey: relay) != nil, account != nil else { return }
    apply(replan(), &output)
  }
}
