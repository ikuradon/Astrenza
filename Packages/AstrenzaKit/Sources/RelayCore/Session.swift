import AstrenzaCore
import NostrKit

public enum SessionTimer: Hashable, Sendable {
  case connection(ConnectionTimer)
  case request(RequestTimer)
  case auth
}

public enum SessionInput: Hashable, Sendable {
  case submit(RequestSpec)
  case cancel(RequestID)
  case publish(Event)
  case withdraw(EventID)
  /// The transport opened.
  case opened
  /// The transport closed or failed to open (`ConnectionInput.closed`).
  case closed(ConnectionEnd, refusedUntil: Instant? = nil)
  /// `ConnectionInput.heldBack`.
  case heldBack(ConnectionHold)
  /// `ConnectionInput.letThrough`.
  case letThrough
  case received(RelayMessage)
  case pong
  case timer(SessionTimer)
  case foreground
  case background
  case networkPath(available: Bool)
  /// `ConnectionInput.pathUpdated`.
  case pathUpdated
  case resetBackoff
  case information(RelayInformation)
  case restoreLearned(LearnedLimits)
  /// The user answered this AUTH question.
  case authAnswer(AuthPrompt, AuthAnswer)
  /// The signer's event for this attempt.
  case authSigned(AuthAttempt, Event)
  /// The signer could not sign for this attempt.
  case authSigningFailed(AuthAttempt, String)
  /// Own relays, the remembered answer or the signer changed for this relay and account.
  case authContext(AuthContext)
  /// Another signer of the account took the old one's place (`AuthMachine.Input.signerReplaced`).
  case authSignerReplaced
  /// The user tries again: a failed AUTH round no longer blocks this connection (`AuthMachine.Input.retry`).
  case authRetry

  public static func closed(code: Int?) -> SessionInput { .closed(ConnectionEnd(code: code)) }
}

/// Connection health as the pool and diagnostics see it.
public enum ConnectionHealth: Hashable, Sendable {
  case healthy
  case suppressed(until: Instant)
  case unsuppressed
  case failing(Bool)
  case closedForGood
}

public enum SessionCommand: Hashable, Sendable {
  case open
  case close(code: Int)
  case send(ClientMessage)
  case sendPing
  case schedule(SessionTimer, at: Instant)
  case cancel(SessionTimer)
  case event(RequestID, Event)
  case caughtUp(RequestID, ChunkEnd)
  /// `RequestCommand.streamServed`.
  case streamServed(RequestID, [EOSEHint])
  /// `RequestCommand.streamInterrupted`.
  case streamInterrupted(RequestID, RelayReason?)
  case finished(RequestID, RequestOutcome)
  /// `RequestCommand.rateLimited`.
  case rateLimited(RequestID, RateLimit)
  /// `RequestCommand.closedAndRetried`.
  case closedAndRetried(RequestID, RelayReason)
  case published(EventID, accepted: Bool, reason: RelayReason)
  case diagnostic(RelayDiagnostic)
  case persistLearned(LearnedLimits)
  case health(ConnectionHealth)
  case askUserForAuth(AuthPrompt)
  /// Take this AUTH question off the screen.
  case withdrawAuthPrompt(AuthPrompt)
  case rememberAuthAnswer(RelayURL, AuthAnswer)
  case signAuth(AuthRequest)
  case routeCannotServe(RelayURL, reason: String)
  case authenticated
}

/// One relay for one account: the connection, request and AUTH machines, wired to each other. Inputs come in arrival
/// order from the shell (or the world loop); commands that one machine gives another are routed at once, depth first,
/// so the order of the output is deterministic. Each machine stays the only owner of its state. A session serves one
/// account: switching accounts means a new session (AUTH state, remembered answers and held messages are per account).
///
/// On a relay the account takes direct messages on, a challenge that was not answered holds every read of messages
/// (`RequestMachine.holdsMessages`): some such relays leave them out without a word. The AUTH machine sees a held read as
/// a refused one, and nothing else is held.
public struct RelaySession: Hashable, Sendable {
  public let relay: RelayURL
  public private(set) var connection: ConnectionMachine
  public private(set) var requests: RequestMachine
  public private(set) var auth: AuthMachine
  /// The wall time passed with the current input.
  private var unixTime: Int64?

  public init(
    relay: RelayURL, account: PublicKey, policy: ConnectionPolicy, auth context: AuthContext,
    random: SeededRandom,
    connectionConfig: ConnectionConfig = ConnectionConfig(), requestConfig: RequestConfig = RequestConfig(),
    authConfig: AuthConfig = AuthConfig()
  ) {
    self.relay = relay
    connection = ConnectionMachine(policy: policy, config: connectionConfig, random: random)
    requests = RequestMachine(config: requestConfig)
    auth = AuthMachine(relay: relay, account: account, context: context, config: authConfig)
  }

  /// The user is asked about AUTH and reads wait for the answer: no read completes here meanwhile. False while only an
  /// event to send waits.
  public var readsWaitForAnswer: Bool { auth.phase == .askingUser && requests.readsNeedAuth }

  /// `unixTime` is the wall time (Unix seconds) at `now`, for the AUTH event's `created_at`.
  public mutating func handle(_ input: SessionInput, now: Instant, unixTime: Int64? = nil) -> [SessionCommand] {
    if let unixTime { self.unixTime = unixTime }
    var output: [SessionCommand] = []
    if case .received(let message) = input {
      received(message, now, &output)
    } else if let requestInput = Self.requestInput(input) {
      request(requestInput, now, &output)
      if connection.isHeld { request(.connectionHeld, now, &output) }
    } else if let connectionInput = Self.connectionInput(input) {
      connect(connectionInput, now, &output)
      if connection.isHeld { request(.connectionHeld, now, &output) }
    } else if let authInput = Self.authInput(input) {
      authenticate(authInput, now, &output)
    }
    return output
  }

  private static func requestInput(_ input: SessionInput) -> RequestInput? {
    switch input {
    case .submit(let spec): .submit(spec)
    case .cancel(let id): .cancel(id)
    case .publish(let event): .publish(event)
    case .withdraw(let id): .withdraw(id)
    case .information(let information): .information(information)
    case .restoreLearned(let learned): .restoreLearned(learned)
    case .timer(.request(let timer)): .timer(timer)
    default: nil
    }
  }

  private static func connectionInput(_ input: SessionInput) -> ConnectionInput? {
    switch input {
    case .opened: .opened
    case .pong: .pong
    case .foreground: .foreground
    case .background: .background
    case .networkPath(let available): .networkPath(available: available)
    case .pathUpdated: .pathUpdated
    case .resetBackoff: .resetBackoff
    case .timer(.connection(let timer)): .timer(timer)
    default: noConnection(input)
    }
  }

  private static func noConnection(_ input: SessionInput) -> ConnectionInput? {
    switch input {
    case .closed(let end, let refusedUntil): .closed(end, refusedUntil: refusedUntil)
    case .heldBack(let hold): .heldBack(hold)
    case .letThrough: .letThrough
    default: nil
    }
  }

  private static func authInput(_ input: SessionInput) -> AuthMachine.Input? {
    switch input {
    case .authAnswer(let prompt, let answer): .userAnswered(prompt, answer)
    case .authSigned(let attempt, let event): .signed(attempt, event)
    case .authSigningFailed(let attempt, let reason): .signingFailed(attempt, reason)
    case .authContext(let context): .updateContext(context)
    case .authSignerReplaced: .signerReplaced
    case .authRetry: .retry
    case .timer(.auth): .timeout
    default: nil
    }
  }

  private mutating func received(_ message: RelayMessage, _ now: Instant, _ output: inout [SessionCommand]) {
    connect(.heard, now, &output)
    switch message {
    case .auth(let challenge):
      authenticate(.challenge(challenge), now, &output)
    case .ok(let id, let accepted, let reason) where auth.authEventIDs.contains(id):
      connect(.answered, now, &output)
      authenticate(.ok(id, accepted: accepted, reason: reason), now, &output)
    case .event, .eose, .ok:
      connect(.answered, now, &output)
      request(.received(message), now, &output)
    default:
      request(.received(message), now, &output)
    }
  }

  // MARK: - Routing

  private mutating func connect(_ input: ConnectionInput, _ now: Instant, _ output: inout [SessionCommand]) {
    for command in connection.handle(input, now: now) {
      if let external = Self.external(command) {
        output.append(external)
        if command == .closedForGood { request(.closedForGood, now, &output) }
        continue
      }
      switch command {
      case .up: request(.connected, now, &output)
      case .attemptFailed: request(.connectAttemptFailed, now, &output)
      case .down:
        authenticate(.disconnected, now, &output)
        request(.disconnected, now, &output)
      default: break
      }
    }
  }

  private static func external(_ command: ConnectionCommand) -> SessionCommand? {
    switch command {
    case .open: .open
    case .close(let code): .close(code: code)
    case .schedule(let timer, let at): .schedule(.connection(timer), at: at)
    case .cancel(let timer): .cancel(.connection(timer))
    case .sendPing: .sendPing
    default: health(command).map(SessionCommand.health)
    }
  }

  private static func health(_ command: ConnectionCommand) -> ConnectionHealth? {
    switch command {
    case .healthy: .healthy
    case .suppressed(let until): .suppressed(until: until)
    case .unsuppressed: .unsuppressed
    case .failing(let failing): .failing(failing)
    case .closedForGood: .closedForGood
    default: nil
    }
  }

  private mutating func request(_ input: RequestInput, _ now: Instant, _ output: inout [SessionCommand]) {
    for command in requests.handle(input, now: now) {
      if let external = Self.external(command) {
        output.append(external)
        continue
      }
      switch command {
      case .authRequired: authenticate(.refused, now, &output)
      case .demand(let demand): connect(.demand(demand), now, &output)
      case .unanswered(let since): connect(.unanswered(since: since), now, &output)
      default: break
      }
    }
  }

  private static func external(_ command: RequestCommand) -> SessionCommand? {
    switch command {
    case .send(let message): .send(message)
    case .schedule(let timer, let at): .schedule(.request(timer), at: at)
    case .cancel(let timer): .cancel(.request(timer))
    case .published(let id, let accepted, let reason): .published(id, accepted: accepted, reason: reason)
    case .diagnostic(let diagnostic): .diagnostic(diagnostic)
    case .persistLearned(let learned): .persistLearned(learned)
    default: answer(command)
    }
  }

  /// What a request received or how it stands, for the shell.
  private static func answer(_ command: RequestCommand) -> SessionCommand? {
    switch command {
    case .event(let id, let event): .event(id, event)
    case .caughtUp(let id, let end): .caughtUp(id, end)
    case .streamServed(let id, let hints): .streamServed(id, hints)
    case .streamInterrupted(let id, let reason): .streamInterrupted(id, reason)
    case .finished(let id, let outcome): .finished(id, outcome)
    case .rateLimited(let id, let limit): .rateLimited(id, limit)
    case .closedAndRetried(let id, let reason): .closedAndRetried(id, reason)
    default: nil
    }
  }

  private mutating func authenticate(_ input: AuthMachine.Input, _ now: Instant, _ output: inout [SessionCommand]) {
    let commands = auth.handle(input, now: now, unixTime: unixTime)
    // Before the commands: a replay after AUTH must find the reads no longer held.
    let holds = auth.context.isMessageRelay && auth.challenge != nil && auth.phase != .authenticated
    if input != .disconnected, holds != requests.holdsMessages { request(.holdMessages(holds), now, &output) }
    for command in commands {
      // A relay may want AUTH for writes alone: only a refused read makes it one that cannot serve the account.
      if case .routeCannotServe = command, !requests.readsNeedAuth { continue }
      if let external = Self.external(command) {
        output.append(external)
        continue
      }
      switch command {
      case .replay: request(.replayAfterAuth, now, &output)
      case .fail(let reason, let forNow):
        output.append(.diagnostic(.authUnavailable(reason)))
        request(.failAwaitingAuth(reason: reason, forNow: forNow), now, &output)
      default: break
      }
    }
  }

  private static func external(_ command: AuthMachine.Command) -> SessionCommand? {
    switch command {
    case .askUser(let prompt): .askUserForAuth(prompt)
    case .withdrawPrompt(let prompt): .withdrawAuthPrompt(prompt)
    case .rememberAnswer(let relay, let answer): .rememberAuthAnswer(relay, answer)
    case .sign(let request): .signAuth(request)
    case .send(let message): .send(message)
    case .authenticated: .authenticated
    case .routeCannotServe(let relay, let reason): .routeCannotServe(relay, reason: reason)
    case .scheduleTimeout(let at): .schedule(.auth, at: at)
    case .cancelTimeout: .cancel(.auth)
    default: nil
    }
  }
}
