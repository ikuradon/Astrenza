import AstrenzaCore

/// The pool-level outage rule (decision 0002, "Transport"): when most relays fail at once, the cause is our network,
/// not the relays. While that holds, the failures are not the relays' fault; when the network path comes back, every
/// failing relay starts over without backoff or suppression.
///
/// Two things hang on it, and they are not measured alike:
///
/// - **What the user is told** (`inOutage`): more than half of the relays are down now, which is failing and not open.
///   A relay that is open again counts as failing until its connection has proved healthy, so a rule that only asks who
///   fails would go on long after the posts came. Beginning and end ask the same, or the line would flicker; it is said
///   only once that has held for `hold`, and taken back at once.
/// - **Who starts over when the path returns**: from the moment most relays fail until none does.
public struct PoolOutageMachine: Hashable, Sendable {
  public enum Input: Hashable, Sendable {
    case relayAdded(RelayURL)
    case relayRemoved(RelayURL)
    /// A connection machine's `failing` command.
    case relayFailing(RelayURL, Bool)
    /// Whether one of our connections to the relay is open.
    case relayOpen(RelayURL, Bool)
    case networkPath(available: Bool)
    /// In the background every connection is closed by us, which says nothing about the relays.
    case foreground(Bool)
    /// The time asked for with `schedule` came.
    case holdEnded
  }

  public enum Command: Hashable, Sendable {
    case outageBegan
    case outageEnded
    /// Give `Input.holdEnded` at this time.
    case schedule(at: Instant)
    case cancelTimer
    /// Give these relays `ConnectionInput.resetBackoff`.
    case resetBackoff([RelayURL])
  }

  /// At least this many relays must be known for a failure wave to count as an outage.
  public var minimumRelays = 2
  /// A change of network takes a few seconds and is no outage.
  public var hold: Interval = .seconds(5)
  public private(set) var relays: Set<RelayURL> = []
  public private(set) var failing: Set<RelayURL> = []
  public private(set) var open: Set<RelayURL> = []
  public private(set) var inOutage = false
  /// Most relays failed, and not all of them have proved healthy since.
  private var failureWave = false
  private var holding = false
  private var foreground = true

  public init() {}

  private func isMost(_ count: Int) -> Bool { relays.count >= minimumRelays && count * 2 > relays.count }

  public mutating func handle(_ input: Input, now: Instant) -> [Command] {
    switch input {
    case .networkPath(let available):
      guard available, failureWave else { return [] }
      failureWave = false
      return allClear() + [.resetBackoff(failing.sorted())]
    case .holdEnded:
      guard holding else { return [] }
      (holding, inOutage) = (false, true)
      return [.outageBegan]
    default: note(input)
    }
    if isMost(failing.count) { failureWave = true } else if failing.isEmpty { failureWave = false }
    guard foreground, isMost(failing.subtracting(open).count) else { return allClear() }
    guard !inOutage, !holding else { return [] }
    holding = true
    return [.schedule(at: now + hold)]
  }

  private mutating func note(_ input: Input) {
    switch input {
    case .relayAdded(let relay): relays.insert(relay)
    case .relayRemoved(let relay):
      relays.remove(relay)
      failing.remove(relay)
      open.remove(relay)
    case .relayFailing(let relay, let isFailing):
      if isFailing { failing.insert(relay) } else { failing.remove(relay) }
    case .relayOpen(let relay, let isOpen):
      if isOpen { open.insert(relay) } else { open.remove(relay) }
    case .foreground(let value): foreground = value
    case .networkPath, .holdEnded: break
    }
  }

  private mutating func allClear() -> [Command] {
    var commands: [Command] = []
    if holding { commands.append(.cancelTimer) }
    if inOutage { commands.append(.outageEnded) }
    (holding, inOutage) = (false, false)
    return commands
  }
}
