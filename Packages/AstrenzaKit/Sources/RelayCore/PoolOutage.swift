import AstrenzaCore

/// The pool-level outage rule (decision 0002, "Transport"): when most relays fail at once, the cause is our network,
/// not the relays. While that holds, the failures are not the relays' fault; when the network path comes back, every
/// failing relay starts over without backoff or suppression.
public struct PoolOutageMachine: Hashable, Sendable {
  public enum Input: Hashable, Sendable {
    case relayAdded(RelayURL)
    case relayRemoved(RelayURL)
    /// A connection machine's `failing` command.
    case relayFailing(RelayURL, Bool)
    case networkPath(available: Bool)
  }

  public enum Command: Hashable, Sendable {
    case outageBegan
    case outageEnded
    /// Give these relays `ConnectionInput.resetBackoff`.
    case resetBackoff([RelayURL])
  }

  /// At least this many relays must be known for a failure wave to count as an outage.
  public var minimumRelays = 2
  public private(set) var relays: Set<RelayURL> = []
  public private(set) var failing: Set<RelayURL> = []
  public private(set) var inOutage = false

  public init() {}

  /// More than half of the known relays are failing.
  private var mostFailing: Bool {
    relays.count >= minimumRelays && failing.count * 2 > relays.count
  }

  public mutating func handle(_ input: Input, now _: Instant) -> [Command] {
    switch input {
    case .relayAdded(let relay): relays.insert(relay)
    case .relayRemoved(let relay):
      relays.remove(relay)
      failing.remove(relay)
    case .relayFailing(let relay, let isFailing):
      if isFailing { failing.insert(relay) } else { failing.remove(relay) }
    case .networkPath(let available):
      guard available, inOutage || mostFailing else { return [] }
      inOutage = false
      let reset = failing.sorted()
      return [.outageEnded] + (reset.isEmpty ? [] : [.resetBackoff(reset)])
    }
    if !inOutage, mostFailing {
      inOutage = true
      return [.outageBegan]
    }
    if inOutage, failing.isEmpty {
      inOutage = false
      return [.outageEnded]
    }
    return []
  }
}
