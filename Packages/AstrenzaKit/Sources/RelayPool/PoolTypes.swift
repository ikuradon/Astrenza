import AstrenzaCore
import NostrCrypto
import NostrKit
import RelayCore
import StoreCore

/// One session: a relay for an account (plan 5.2, D17: sockets are per account, never shared across accounts).
public struct SessionKey: Hashable, Comparable, Sendable, CustomStringConvertible {
  public let relay: RelayURL
  public let account: PublicKey

  public init(relay: RelayURL, account: PublicKey) {
    self.relay = relay
    self.account = account
  }

  public static func < (lhs: SessionKey, rhs: SessionKey) -> Bool {
    (lhs.relay, lhs.account.hex) < (rhs.relay, rhs.account.hex)
  }

  public var description: String { "\(relay) for \(account.hex.prefix(8))" }
}

/// Why the account uses a relay; it sets the connection policy. Whether AUTH may run without asking (R13) follows the
/// account's own relays (`RelayPool.setOwnRelays`), whatever the role, and the role only until the pool was told them.
public enum RelayRole: Hashable, Sendable {
  /// The account's own NIP-65 relays: kept open.
  case own
  /// Outbox relays of followed authors: lazy.
  case outbox
  /// Bootstrap and discovery relays (R10): lazy.
  case discovery

  public var policy: ConnectionPolicy { self == .own ? .keep : .lazy }
  public var isOwnRelay: Bool { self == .own }
}

/// Identifies one AUTH question on screen. Unique per question, so an answer can never be taken for a later question
/// on the same relay, account or connection.
public struct AuthQuestionID: Hashable, Comparable, Sendable, CustomStringConvertible {
  public let value: UInt64

  public init(value: UInt64) {
    self.value = value
  }

  public static func < (lhs: AuthQuestionID, rhs: AuthQuestionID) -> Bool { lhs.value < rhs.value }
  public var description: String { "question #\(value)" }
}

/// "Authenticate to this relay as this account?" (R13, S3, S3a). The answer goes back with `RelayPool.answerAuth`.
public struct AuthQuestion: Hashable, Sendable {
  public let id: AuthQuestionID
  public let relay: RelayURL
  public let account: PublicKey

  public init(id: AuthQuestionID, relay: RelayURL, account: PublicKey) {
    self.id = id
    self.relay = relay
    self.account = account
  }
}

/// What happened on a session's socket, for relay diagnostics.
public enum ConnectionNote: Hashable, Sendable {
  case opening
  case opened
  case closedByRelay(code: Int?)
  case closedByClient(code: Int)
  case pingSent
  case pong
  /// A frame that did not decode (its content is not kept).
  case undecodableFrame(NostrDecodingError)
}

/// A session's state as a sync shell sees it (decision 0002, M2b-5b): the connection phase, whether an AUTH question is
/// open there, and the limits the session plans with. The pool reports it whenever it changes, in order with the
/// session's other output.
public struct SessionStatus: Hashable, Sendable {
  public let phase: ConnectionMachine.Phase
  /// The AUTH machine asks the user (S3a) and reads wait for the answer: none there can complete meanwhile.
  public let authQuestionOpen: Bool
  public let limits: EffectiveLimits
  public let learned: LearnedLimits
  /// Failed connection attempts and drops since the last healthy connection (`Connection.failures`): the sync machine
  /// degrades a relay that keeps failing (decision 0002).
  public let failures: Int
  /// Why nobody connects to the relay now, and until when.
  public let hold: ConnectionHold?

  public init(
    phase: ConnectionMachine.Phase, authQuestionOpen: Bool, limits: EffectiveLimits, learned: LearnedLimits,
    failures: Int = 0, hold: ConnectionHold? = nil
  ) {
    self.phase = phase
    self.authQuestionOpen = authQuestionOpen
    self.limits = limits
    self.learned = learned
    self.failures = failures
    self.hold = hold
  }

  public init(_ session: RelaySession) {
    self.init(
      phase: session.connection.phase, authQuestionOpen: session.readsWaitForAnswer,
      limits: session.requests.limits, learned: session.requests.learned, failures: session.connection.failures,
      hold: session.connection.hold)
  }
}

/// How many sessions the pool may hold at once (plan 5.2; decision 0002, M2b-5 shell line: the socket cap together with
/// the relay budget). A session holds at most one socket, so capping sessions caps sockets. Nil means no cap.
public struct SessionLimits: Hashable, Sendable {
  /// Sessions of any role.
  public var socketCap: Int?
  /// Sessions of the account's own relays and outbox relays: the relays the outbox budget counts (discovery sessions
  /// count only toward the socket cap).
  public var relayBudget: Int?

  public init(socketCap: Int? = nil, relayBudget: Int? = nil) {
    self.socketCap = socketCap
    self.relayBudget = relayBudget
  }

  public static let unlimited = SessionLimits()
}

/// Something the shell dropped on purpose, so tests and diagnostics can see the routing rules at work.
public enum PoolDrop: Hashable, Sendable {
  /// An answer that counts for nothing: the question was answered already, was never asked or was withdrawn too long
  /// ago, or it is a yes to a question older than the last one answered for that relay and account.
  case answerWithoutQuestion(AuthQuestionID)
  /// A signer result for a session that was closed (or replaced) while it signed.
  case signerResultWithoutSession(SessionKey)
  /// A signer result from a signer that was detached or replaced while it signed.
  case signerResultFromReplacedSigner(SessionKey)
  /// A session the session limits did not allow: it was not opened.
  case sessionLimitReached(SessionKey)
}

/// The pool's output, in order. Events reach the store (when one is attached) before they are reported, and every
/// event of a request is reported before the request's `caughtUp` or `finished` (decision 0002: EOSE never overtakes
/// the EVENTs before it).
public enum PoolEvent: Hashable, Sendable {
  /// Verified events of a request, in wire order (also events another relay already sent: a pager needs every event
  /// a relay returned).
  case events(SessionKey, RequestID, [VerifiedEvent])
  /// An event that failed verification; it goes nowhere else.
  case rejected(SessionKey, RequestID, EventID, EventVerificationResult)
  case caughtUp(SessionKey, RequestID, ChunkEnd)
  /// Every chunk of a stream is open and answered since it was last sent (`RequestCommand.streamServed`).
  case streamServed(SessionKey, RequestID, [EOSEHint])
  /// A chunk of a stream stopped being served (`RequestCommand.streamInterrupted`).
  case streamInterrupted(SessionKey, RequestID, RelayReason?)
  case finished(SessionKey, RequestID, RequestOutcome)
  /// The relay closed a chunk of a request `rate-limited`; the request goes on after the wait
  /// (`RequestCommand.rateLimited`).
  case rateLimited(SessionKey, RequestID, RateLimit)
  /// The relay closed a chunk of a request and the transport sends it again (`RequestCommand.closedAndRetried`).
  case closedAndRetried(SessionKey, RequestID, RelayReason)
  /// The one answer to an event sent with `RelayPool.publish`: whether the relay took it, and its reason (NIP-01
  /// `OK`). Not taken is also how an event ends that did not get through (`RequestConfig.publishAttempts`; reason
  /// `error:`) or whose AUTH failed (`auth-required:`): whoever sent it decides when to try again.
  case published(SessionKey, EventID, accepted: Bool, reason: RelayReason)
  case diagnostic(SessionKey, RelayDiagnostic)
  case health(SessionKey, ConnectionHealth)
  case connection(SessionKey, ConnectionNote)
  /// A relay's NIP-11 document arrived (or could not be read: nil).
  case information(RelayURL, RelayInformationDocument?)
  case authQuestion(AuthQuestion)
  case authQuestionWithdrawn(AuthQuestionID)
  /// Remember this answer for the session's relay and account (`Sync` saves it; `openSession` takes it back).
  case authAnswerRemembered(SessionKey, AuthAnswer)
  case authenticated(SessionKey)
  /// The account has a signer from here on: every `routeCannotServe` for want of one was reported before this.
  case signerReady(PublicKey)
  case routeCannotServe(SessionKey, reason: String)
  /// Most relays fail at once (our network), or that ended.
  case outage(Bool)
  /// A store write failed: none of these events (one write batch from the relay) were stored. They are still reported
  /// with their request, so a sync shell must record no coverage over them (decision 0002, M2b-5 shell line).
  case storeFailed(RelayURL, [EventID], String)
  /// The session's status changed (also its first status).
  case status(SessionKey, SessionStatus)
  case sessionClosed(SessionKey)
  case dropped(PoolDrop)
}

/// Receives the pool's output in order, one batch at a time; the next batch waits until this returns.
public protocol RelayPoolOutput: Sendable {
  func receive(_ events: [PoolEvent]) async
}

/// The store write hook: verified events land here before they are reported (plan 4.2). Events another relay already
/// sent come again, so the store can record which relays sent each one. `requests`: which one brought it, for each event.
/// Returns how many of them it did not have.
public protocol PoolEventStore: Sendable {
  func store(_ events: [VerifiedEvent], from relay: RelayURL, for requests: [RequestID]) async throws -> Int
}

/// Where learned limits live between launches, per relay, with wall-clock times (decision 0002).
public protocol LearnedLimitsPersistence: Sendable {
  func load(relay: RelayURL) async -> PersistedLearnedLimits?
  func save(_ limits: PersistedLearnedLimits, relay: RelayURL) async
}

/// Reads a relay's NIP-11 document.
public protocol RelayInformationFetcher: Sendable {
  func fetch(_ relay: RelayURL) async throws -> RelayInformationDocument
}

/// How the pool behaves; the defaults are the decided values (decision 0002, "Transport").
public struct RelayPoolConfiguration: Sendable {
  /// Names the app, never the account.
  public var userAgent = "Astrenza/0.1"
  /// 16 MiB: above the largest kind 3 lists seen, well above the 1 MiB default.
  public var maximumMessageSize = 16 * 1024 * 1024
  public var connection = ConnectionConfig()
  /// The relays that get another one than `connection`.
  public var connections: [RelayURL: ConnectionConfig] = [:]
  public var request = RequestConfig()
  public var auth = AuthConfig()
  /// Events verified together at most (a batch is split across cores).
  public var verificationBatchLimit = 512
  /// Verified ids remembered with their signature only (`id -> sig` as hex strings, about 450 bytes each whatever the
  /// event's size: about 23 MB at 50k), so the same event from another relay is not Schnorr-checked again.
  public var verifiedCacheCapacity = 50_000
  /// Sessions the pool may hold at once; changed later with `RelayPool.setSessionLimits`.
  public var sessionLimits = SessionLimits.unlimited
  /// Seeds the backoff jitter of every session.
  public var seed: UInt64

  public init(seed: UInt64) {
    self.seed = seed
  }
}

/// Everything the pool does I/O or reads time through.
public struct RelayPoolEnvironment: Sendable {
  public var transport: any WebSocketTransport
  public var informationFetcher: any RelayInformationFetcher
  public var timerHost: any TimerHost
  public var monotonicClock: any MonotonicClock
  public var wallClock: any WallClock
  public var output: any RelayPoolOutput
  public var eventStore: (any PoolEventStore)?
  public var learnedLimits: (any LearnedLimitsPersistence)?
  /// Asked for every request before it goes to a session: one it refuses is never sent (`RelayPool.submit`). What is
  /// published is no request.
  public var mayRead: (@Sendable (RelayURL, [Filter]) -> Bool)?
  /// Counts what goes over the pool's sockets (docs/spec.md, "Data use").
  public var meter: DataUseMeter?
  /// What the relays of a pool with one purpose are for. Nil: what they are asked says it.
  public var purpose: RelayPurposes?
  /// How often the app connected to each relay lately. Nil: the pool keeps that for itself.
  public var ledger: SharedConnectionLedger?
  /// Whether the ledger may hold this pool's connections back.
  public var connectionRule = ConnectionLedger.Rule.held

  public init(
    transport: any WebSocketTransport, informationFetcher: any RelayInformationFetcher, timerHost: any TimerHost,
    monotonicClock: any MonotonicClock, wallClock: any WallClock, output: any RelayPoolOutput,
    eventStore: (any PoolEventStore)? = nil, learnedLimits: (any LearnedLimitsPersistence)? = nil
  ) {
    self.transport = transport
    self.informationFetcher = informationFetcher
    self.timerHost = timerHost
    self.monotonicClock = monotonicClock
    self.wallClock = wallClock
    self.output = output
    self.eventStore = eventStore
    self.learnedLimits = learnedLimits
  }

  /// URLSession WebSockets and NIP-11, the system clocks and real timers.
  public static func live(
    configuration: RelayPoolConfiguration, output: any RelayPoolOutput, eventStore: (any PoolEventStore)? = nil,
    learnedLimits: (any LearnedLimitsPersistence)? = nil
  ) -> RelayPoolEnvironment {
    let clock = SystemMonotonicClock()
    return RelayPoolEnvironment(
      transport: URLSessionTransport(),
      informationFetcher: URLSessionInformationFetcher(userAgent: configuration.userAgent),
      timerHost: TaskTimerHost(clock: clock), monotonicClock: clock, wallClock: SystemWallClock(), output: output,
      eventStore: eventStore, learnedLimits: learnedLimits)
  }
}
