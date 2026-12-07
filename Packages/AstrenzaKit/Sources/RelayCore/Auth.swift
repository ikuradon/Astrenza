import AstrenzaCore
import NostrKit

/// The user's answer to "authenticate to this relay?", remembered per relay and account.
public enum AuthAnswer: String, Hashable, Sendable {
  case allow
  case deny
}

/// What the account knows about authenticating to one relay (decisions R13 and S3).
public struct AuthContext: Hashable, Sendable {
  /// The account's own NIP-65 relays (and DM relays later) authenticate without asking.
  public var isOwnRelay: Bool
  /// The user's remembered answer for this relay and account, if they gave one.
  public var rememberedAnswer: AuthAnswer?
  /// False for a read-only account: AUTH cannot complete.
  public var hasSigner: Bool

  public init(isOwnRelay: Bool, rememberedAnswer: AuthAnswer? = nil, hasSigner: Bool) {
    self.isOwnRelay = isOwnRelay
    self.rememberedAnswer = rememberedAnswer
    self.hasSigner = hasSigner
  }
}

/// How long an AUTH round may wait before the messages it holds end.
public struct AuthConfig: Hashable, Sendable {
  /// For a challenge or the relay's OK.
  public var timeout: Interval
  /// For the signer (a remote signer may need the user's approval).
  public var signingTimeout: Interval

  public init(timeout: Interval = .seconds(30), signingTimeout: Interval = .seconds(120)) {
    self.timeout = timeout
    self.signingTimeout = signingTimeout
  }
}

/// The unsigned NIP-42 event the signer is asked to sign: kind 22242, the relay and challenge tags, empty content and
/// the time the attempt started.
public struct AuthTemplate: Hashable, Sendable {
  public static let kind = 22242

  public let relay: RelayURL
  public let challenge: String
  /// Unix seconds.
  public let createdAt: Int64

  public init(relay: RelayURL, challenge: String, createdAt: Int64) {
    self.relay = relay
    self.challenge = challenge
    self.createdAt = createdAt
  }

  public var kind: Int { Self.kind }
  public var tags: [Tag] { [["relay", relay.string], ["challenge", challenge]] }
  public var content: String { "" }

  /// A signed event answers this template only if it is exactly this template: kind 22242, exactly one relay tag
  /// equal to this relay, exactly one challenge tag equal to this challenge, no other tags, empty content and this
  /// `created_at`.
  public func matches(_ event: Event) -> Bool {
    event.kind == kind && event.content == content && event.createdAt == createdAt
      && event.tags.count == tags.count && tags.allSatisfy(event.tags.contains)
  }
}

/// One signing attempt, bound to one connection: a signer's answer counts only for the attempt that is still pending
/// on the current connection, so a repeated challenge value (A, B, A, or the same value on a new connection) never
/// matches an older attempt.
public struct AuthAttempt: Hashable, Sendable {
  /// The connection generation (it grows on every disconnect).
  public let connection: Int
  /// Counts the attempts of this machine.
  public let number: Int
}

/// What the signer is asked for: the template, and the attempt its answer must name.
public struct AuthRequest: Hashable, Sendable {
  public let attempt: AuthAttempt
  public let template: AuthTemplate
}

/// NIP-42 AUTH for one relay and account (decisions R13 and S3).
///
/// - A challenge alone never answers or prompts: it is only remembered (the latest one wins).
/// - After a refusal with `auth-required` (CLOSED or OK, reported by the request machine, which holds the refused
///   messages): an allowed relay (own relay, or a remembered yes) is authenticated silently with the latest
///   challenge; a relay with no remembered answer asks the user once, and the answer is remembered for this relay and
///   account; a remembered no ends the held messages.
/// - After `OK true` for our AUTH event the held messages are replayed (the request machine replays each once, so a
///   message refused only after the OK, sent before it, is replayed too); anything else ends them, and a failed round
///   (`OK false`, a timeout, a signer failure) is not tried again on the same connection.
/// - Without a signer the relay is reported as a route that cannot serve this account. Every context update rechecks
///   the signer: removed while signing (or waiting for a challenge), the round ends, the held messages fail and an
///   outstanding signature is never sent; removed while the question is open, the question is withdrawn, the held
///   messages fail, and a later answer is only remembered. `sign()` itself refuses without a signer.
/// - Signing is a command: the signer lives outside RelayCore. Every signing attempt has an id bound to the current
///   connection (`AuthAttempt`); a new challenge while signing starts a new attempt. A signed event is sent only for
///   the pending attempt and only if it is exactly the pending template; a signer failure counts only for the pending
///   attempt. Signing has its own, longer timeout (remote and biometric signers can take a while). The template's
///   `created_at` is the wall time the shell passes with its inputs (`unixTime`), carried forward on the monotonic
///   clock.
/// - The context (own relays, remembered answers, a signer) can change during the session (`updateContext`). One
///   machine serves one account: switching accounts means a new session.
public struct AuthMachine: Hashable, Sendable {
  public enum Phase: Hashable, Sendable {
    case idle
    case askingUser
    /// Allowed, but the relay has not sent a challenge yet on this connection.
    case awaitingChallenge
    case signing(AuthRequest)
    case awaitingOK(EventID)
    case authenticated
    /// A round failed on this connection; refusals end at once until it closes.
    case failed
    case cannotServe
  }

  public enum Input: Hashable, Sendable {
    case challenge(String)
    /// A message was refused with `auth-required` and is held.
    case refused
    case userAnswered(AuthAnswer)
    /// The signer's event for this attempt.
    case signed(AuthAttempt, Event)
    /// The signer could not sign for this attempt.
    case signingFailed(AuthAttempt, String)
    /// Own relays, the remembered answer or the signer changed.
    case updateContext(AuthContext)
    /// An OK for our AUTH event.
    case ok(EventID, accepted: Bool, reason: RelayReason)
    case disconnected
    /// The AUTH timeout fired.
    case timeout
  }

  public enum Command: Hashable, Sendable {
    case askUser(RelayURL)
    /// The open question no longer applies (for example the signer was removed): take it off the screen.
    case withdrawPrompt(RelayURL)
    case rememberAnswer(RelayURL, AuthAnswer)
    case sign(AuthRequest)
    case send(ClientMessage)
    case authenticated
    /// Replay the held messages (`RequestInput.replayAfterAuth`).
    case replay
    /// End the held messages (`RequestInput.failAwaitingAuth`).
    case fail(String)
    case routeCannotServe(RelayURL, reason: String)
    case scheduleTimeout(at: Instant)
    case cancelTimeout
  }

  public let relay: RelayURL
  public private(set) var context: AuthContext
  public private(set) var phase: Phase = .idle
  public private(set) var challenge: String?
  /// AUTH events sent, for the session to route their OK here.
  public private(set) var authEventIDs: Set<EventID> = []
  /// Set when the user was asked and the connection went away before the answer: the answer is only remembered.
  private var answerOnly = false
  private var timeoutScheduled = false
  /// The connection generation: it grows on every disconnect.
  public private(set) var connection = 0
  private var attempts = 0
  /// The last wall time the shell passed, and when.
  private var wallClock: WallClock?
  private var now = Instant.zero

  struct WallClock: Hashable, Sendable {
    var unix: Int64
    var at: Instant
  }
  /// How long AUTH may wait for a challenge or the relay's OK before the held messages end.
  public var timeout: Interval
  /// How long AUTH may wait for the signer.
  public var signingTimeout: Interval

  public init(relay: RelayURL, context: AuthContext, config: AuthConfig = AuthConfig()) {
    self.relay = relay
    self.context = context
    timeout = config.timeout
    signingTimeout = config.signingTimeout
  }

  private var permission: AuthAnswer? {
    context.isOwnRelay ? .allow : context.rememberedAnswer
  }

  /// Waiting on the relay or the signer (not on the user, who may take as long as they like).
  private var isWaiting: Bool {
    switch phase {
    case .awaitingChallenge, .signing, .awaitingOK: true
    default: false
    }
  }

  /// `unixTime` is the wall time (Unix seconds) at `now`; the shell passes it so the AUTH event's `created_at` is
  /// right. Without one the template counts seconds from the monotonic origin (tests).
  public mutating func handle(_ input: Input, now: Instant, unixTime: Int64? = nil) -> [Command] {
    self.now = now
    if let unixTime { wallClock = WallClock(unix: unixTime, at: now) }
    let before = phase
    var commands = transition(input)
    if isWaiting, phase != before || !timeoutScheduled {
      timeoutScheduled = true
      let wait = if case .signing = phase { signingTimeout } else { timeout }
      commands.append(.scheduleTimeout(at: now + wait))
    } else if !isWaiting, timeoutScheduled {
      timeoutScheduled = false
      commands.append(.cancelTimeout)
    }
    return commands
  }

  private mutating func transition(_ input: Input) -> [Command] {
    switch input {
    case .challenge(let value):
      challenge = value
      switch phase {
      case .awaitingChallenge: return sign()
      // The latest challenge is the one to sign.
      case .signing(let pending) where value != pending.template.challenge: return sign()
      default: return []
      }
    case .refused: return refused()
    case .userAnswered(let answer): return answered(answer)
    case .signed, .signingFailed: return signerAnswered(input)
    case .ok(let id, let accepted, let reason): return relayAnswered(id, accepted: accepted, reason: reason)
    case .timeout, .disconnected: return interrupted(by: input)
    case .updateContext(let context): return contextChanged(to: context)
    }
  }

  /// The timeout fired or the connection went away.
  private mutating func interrupted(by input: Input) -> [Command] {
    if input == .timeout {
      guard isWaiting else { return [] }
      timeoutScheduled = false
      phase = .failed
      return [.fail("AUTH timed out")]
    }
    challenge = nil
    connection += 1
    switch phase {
    case .cannotServe: break
    case .askingUser: answerOnly = true
    default: phase = .idle
    }
    return []
  }

  /// Answers for an earlier template (an older challenge or connection) and events that do not match the pending
  /// template are ignored.
  private mutating func signerAnswered(_ input: Input) -> [Command] {
    guard case .signing(let pending) = phase, pending.attempt.connection == connection else { return [] }
    if case .signingFailed(let attempt, let reason) = input {
      guard attempt == pending.attempt else { return [] }
      phase = .failed
      return [.fail("signing failed: \(reason)")]
    }
    guard case .signed(let attempt, let event) = input, attempt == pending.attempt, pending.template.matches(event)
    else { return [] }
    phase = .awaitingOK(event.id)
    authEventIDs.insert(event.id)
    return [.send(.auth(event))]
  }

  private mutating func relayAnswered(_ id: EventID, accepted: Bool, reason: RelayReason) -> [Command] {
    guard phase == .awaitingOK(id) else { return [] }
    if accepted {
      phase = .authenticated
      return [.authenticated, .replay]
    }
    phase = .failed
    return [.fail("AUTH refused: \(reason.raw)")]
  }

  private mutating func refused() -> [Command] {
    switch phase {
    case .askingUser where !answerOnly, .awaitingChallenge, .signing, .awaitingOK:
      return []  // Already on the way; the message stays held with the others.
    case .authenticated:
      // Sent before the AUTH completed and refused only now: replayed, with no second AUTH round (a message refused
      // again after its replay is ended by the request machine).
      return [.replay]
    case .failed:
      return [.fail("AUTH failed on this connection")]
    case .cannotServe:
      return [.fail("AUTH needs a signer")]
    case .idle, .askingUser:
      break
    }
    guard context.hasSigner else { return cannotServe() }
    switch permission {
    case .allow: return sign()
    case .deny: return [.fail("AUTH not permitted for this relay")]
    case nil:
      if phase == .askingUser {
        answerOnly = false  // The question is still open; its answer now applies to this refusal.
        return []
      }
      phase = .askingUser
      answerOnly = false  // A new question: its answer applies to this connection.
      return [.askUser(relay)]
    }
  }

  private mutating func answered(_ answer: AuthAnswer) -> [Command] {
    context.rememberedAnswer = answer
    let remember = Command.rememberAnswer(relay, answer)
    // An answer to a question that was withdrawn is only remembered.
    guard phase == .askingUser else { return [remember] }
    if answerOnly {
      answerOnly = false
      phase = .idle
      return [remember]
    }
    guard answer == .allow else {
      phase = .idle
      return [remember, .fail("AUTH declined by the user")]
    }
    return [remember] + sign()
  }

  /// A new context applies at once: a round in progress stops if it is no longer permitted, an open question is settled
  /// by an answer given elsewhere, and a signer added to a read-only account lets the next refusal authenticate.
  private mutating func contextChanged(to context: AuthContext) -> [Command] {
    self.context = context
    if !context.hasSigner { return signerRemoved() }
    switch phase {
    case .cannotServe where context.hasSigner:
      phase = .idle
    case .awaitingChallenge, .signing:
      if permission != .allow {
        phase = .idle
        return [.fail("AUTH no longer permitted")]
      }
    case .askingUser where !answerOnly:
      if permission == .allow { return sign() }
      if permission == .deny {
        phase = .idle
        return [.fail("AUTH not permitted for this relay")]
      }
    default: break
    }
    return []
  }

  /// The signer is gone: a round in progress or an open question for this connection ends as cannot-serve.
  private mutating func signerRemoved() -> [Command] {
    switch phase {
    case .askingUser where !answerOnly:
      return [.withdrawPrompt(relay)] + cannotServe()
    case .askingUser:
      // The question was asked on an earlier connection: nothing is held on this one.
      answerOnly = false
      phase = .idle
      return [.withdrawPrompt(relay)]
    case .awaitingChallenge, .signing:
      return cannotServe()
    default:
      return []
    }
  }

  private mutating func cannotServe() -> [Command] {
    phase = .cannotServe
    answerOnly = false
    return [.routeCannotServe(relay, reason: "AUTH required without a signer"), .fail("AUTH needs a signer")]
  }

  /// Signs with the latest challenge, or waits for one. Never without a signer.
  private mutating func sign() -> [Command] {
    guard context.hasSigner else { return cannotServe() }
    guard let challenge else {
      phase = .awaitingChallenge
      return []
    }
    attempts += 1
    let createdAt =
      if let wallClock { wallClock.unix + (now - wallClock.at).milliseconds / 1000 } else { now.milliseconds / 1000 }
    let request = AuthRequest(
      attempt: AuthAttempt(connection: connection, number: attempts),
      template: AuthTemplate(relay: relay, challenge: challenge, createdAt: createdAt))
    phase = .signing(request)
    return [.sign(request)]
  }
}
