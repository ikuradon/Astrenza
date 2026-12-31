import AstrenzaCore

/// Whether a relay's connection is held open (decision 0002, "Transport").
public enum ConnectionPolicy: Hashable, Sendable {
  /// The account's own relays: connected while the app is in the foreground and the network is up.
  case keep
  /// Outbox and discovery relays: connected while requests need them, closed after an idle grace.
  case lazy
}

public struct ConnectionConfig: Hashable, Sendable {
  public var backoffBase: Interval = .seconds(1)
  public var backoffCap: Interval = .seconds(30)
  /// Jitter in percent of the (capped) delay, applied both ways.
  public var jitterPercent: Int64 = 20
  /// A connection is healthy once it has been open this long and the relay answered EVENT, EOSE or OK on it.
  public var healthyAfter: Interval = .seconds(30)
  /// Consecutive failed attempts after which the relay's health is suppressed.
  public var suppressAfterFailures = 5
  public var suppressionBase: Interval = .minutes(5)
  public var suppressionCap: Interval = .hours(1)
  public var idleGrace: Interval = .seconds(30)
  public var pingInterval: Interval = .seconds(120)
  public var pingTimeout: Interval = .seconds(15)
  /// How long an attempt to connect may take: this long after so many in a row that took too long. Not the first for
  /// ever: the name, the connection, TLS and the upgrade are four ways there and back, which a slow network needs
  /// longer for.
  public var attemptLimits: [Interval] = [.seconds(10), .seconds(20), .seconds(40), .seconds(60)]
  /// How long a socket that may be dead has for a sign of life.
  public var signTimeout: Interval = .seconds(10)

  public init() {}
}

public enum ConnectionTimer: Hashable, Sendable, CaseIterable {
  case reconnect
  case healthy
  case idleGrace
  case ping
  case pingTimeout
  /// The attempt takes too long.
  case attempt
  case signOfLife
}

public enum ConnectionInput: Hashable, Sendable {
  /// Whether requests currently need the connection (queued or active subscriptions, publishes).
  case demand(Bool)
  /// The transport opened.
  case opened
  /// The transport closed or failed to open. `refusedUntil`: the relay wants fewer connections, and is left alone so
  /// long, whatever else happens.
  case closed(ConnectionEnd, refusedUntil: Instant? = nil)
  /// Nobody may connect now: the answer to `open` when the app connected to the relay too often lately.
  case heldBack(ConnectionHold)
  /// The floor does not count for the next attempt: somebody waits for it.
  case letThrough
  /// The relay answered EVENT, EOSE or OK on this connection.
  case answered
  case pong
  /// Something came over the socket, whatever it was.
  case heard
  /// What went out at this moment was not answered in its time.
  case unanswered(since: Instant)
  case timer(ConnectionTimer)
  case background
  case foreground
  /// The path went away, came back or changed to another one.
  case networkPath(available: Bool)
  /// The path told of itself without a change that shows: the socket may be dead all the same.
  case pathUpdated
  /// The pool decided a failure wave was our network: start over without backoff or suppression.
  case resetBackoff

  public static func closed(code: Int?) -> ConnectionInput { .closed(ConnectionEnd(code: code)) }
}

public enum ConnectionCommand: Hashable, Sendable {
  /// Connect, or say `heldBack`.
  case open
  case close(code: Int)
  case schedule(ConnectionTimer, at: Instant)
  case cancel(ConnectionTimer)
  case sendPing
  /// The connection is open: requests may be sent.
  case up
  /// The connection is gone: requests in flight are interrupted.
  case down
  /// A connection attempt failed before it opened: requests waiting for it cannot be sent now.
  case attemptFailed
  /// The connection proved healthy; the backoff is back at its first step.
  case healthy
  case suppressed(until: Instant)
  case unsuppressed
  /// Whether the relay is failing (since its last healthy connection), for the pool's outage rule.
  case failing(Bool)
  /// The relay closed with code 4000: no reconnect.
  case closedForGood
}

/// The connection lifecycle of one relay: connect on demand or policy, capped exponential backoff with seeded jitter
/// that resets only after a healthy connection, health suppression after sustained failure while reconnects go on,
/// a limit for each attempt, and a ping now and then and whenever the socket may be dead (decision 0002, "Transport").
public struct ConnectionMachine: Hashable, Sendable {
  public enum Phase: Hashable, Sendable {
    case idle
    case connecting
    case open(since: Instant)
    case waiting(until: Instant)
    case background
    case offline
    case closedForGood
  }

  /// WebSocket close code with which a relay says not to reconnect.
  public static let doNotReconnectCode = 4000
  public static let normalCloseCode = 1000

  public let policy: ConnectionPolicy
  public let config: ConnectionConfig
  public internal(set) var phase: Phase = .idle
  /// Failed attempts since the last healthy connection; the next delay is drawn from this step.
  public internal(set) var failures = 0
  public internal(set) var suppressedUntil: Instant?
  /// Nobody connects before it is over: no path, no return to the front and no `resetBackoff` skips it.
  public internal(set) var hold: ConnectionHold?
  var suppressionLevel = 0
  var demand = false
  var graceRunning = false
  var foreground = true
  var pathAvailable = true
  var answered = false
  var healthyReached = false
  var failingReported = false
  /// The socket was asked for a sign of life.
  var isChecking = false
  /// When something last came over the socket, or it opened.
  var heardAt = Instant.zero
  /// Attempts in a row that took too long.
  var slowAttempts = 0
  var scheduled: Set<ConnectionTimer> = []
  var random: SeededRandom

  public init(policy: ConnectionPolicy, config: ConnectionConfig = ConnectionConfig(), random: SeededRandom) {
    self.policy = policy
    self.config = config
    self.random = random
  }

  public var isOpen: Bool {
    if case .open = phase { return true }
    return false
  }

  /// Nobody connects for a while, however much the relay is wanted.
  var isHeld: Bool {
    if case .waiting = phase { hold != nil } else { false }
  }

  public func isSuppressed(at now: Instant) -> Bool {
    suppressedUntil.map { now < $0 } ?? false
  }

  var wanted: Bool {
    policy == .keep || demand || graceRunning
  }

  public mutating func handle(_ input: ConnectionInput, now: Instant) -> [ConnectionCommand] {
    var commands: [ConnectionCommand] = []
    switch input {
    case .demand(let value): setDemand(value, now: now, &commands)
    case .opened: opened(now: now, &commands)
    case .closed, .heldBack, .letThrough: noConnection(input, now: now, &commands)
    case .answered, .pong, .heard, .unanswered: socket(input, now: now, &commands)
    case .timer(let timer): fired(timer, now: now, &commands)
    case .background: goBackground(&commands)
    case .foreground: goForeground(now: now, &commands)
    case .networkPath(let available): networkPath(available: available, now: now, &commands)
    case .pathUpdated: askForSign(now: now, &commands)
    case .resetBackoff: resetBackoff(now: now, &commands)
    }
    return commands
  }
}
