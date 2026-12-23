import AstrenzaCore
import NostrKit

/// The user's answer to "authenticate to this relay?", remembered per relay and account.
public enum AuthAnswer: String, Hashable, Sendable {
  case allow
  case deny
}

/// What the account knows about authenticating to one relay (decisions R13 and S3).
public struct AuthContext: Hashable, Sendable {
  /// The account's own relays (NIP-65, and those it takes direct messages on) authenticate without asking.
  public var isOwnRelay: Bool
  /// One of the relays the account takes direct messages on (its kind 10050). `RelaySession` reads it, the AUTH machine
  /// does not.
  public var isMessageRelay: Bool
  /// The user's remembered answer for this relay and account, if they gave one.
  public var rememberedAnswer: AuthAnswer?
  /// False for a read-only account: AUTH cannot complete.
  public var hasSigner: Bool
  /// False on a relay met only in passing, such as one a quote's hint names: without a remembered answer it is refused
  /// and the user is not asked, or any post could make the app ask.
  public var mayAsk: Bool

  public init(
    isOwnRelay: Bool, isMessageRelay: Bool = false, rememberedAnswer: AuthAnswer? = nil, hasSigner: Bool,
    mayAsk: Bool = true
  ) {
    self.isOwnRelay = isOwnRelay
    self.isMessageRelay = isMessageRelay
    self.rememberedAnswer = rememberedAnswer
    self.hasSigner = hasSigner
    self.mayAsk = mayAsk
  }
}

/// How long an AUTH round may wait before the messages it holds end.
public struct AuthConfig: Hashable, Sendable {
  /// For a challenge or the relay's OK.
  public var timeout: Interval
  /// For the signer (a remote signer may need the user's approval): one deadline per connection, from the first
  /// signing start; a rotating challenge does not move it.
  public var signingTimeout: Interval
  /// Signing attempts per connection (the first one and the re-signs for new challenges).
  public var maxSigningAttempts: Int

  public init(timeout: Interval = .seconds(30), signingTimeout: Interval = .seconds(120), maxSigningAttempts: Int = 3) {
    self.timeout = timeout
    self.signingTimeout = signingTimeout
    self.maxSigningAttempts = maxSigningAttempts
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
  /// `created_at`. Tags compare by UTF-8 bytes: Swift's `==` takes canonically equivalent strings (NFC and NFD) for
  /// equal, and a relay does not.
  public func matches(_ event: Event) -> Bool {
    event.kind == kind && event.content.isEmpty && event.createdAt == createdAt && event.tags.count == tags.count
      && tags.allSatisfy { tag in
        event.tags.contains { $0.fields.elementsEqual(tag.fields) { $0.utf8.elementsEqual($1.utf8) } }
      }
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

/// One AUTH question to the user: for this relay and account, asked on this connection. At most one question per
/// relay and account is open at a time; a second one is asked only after the first was answered or withdrawn. An
/// answer signs only for the question still open on the connection it was asked on: a yes to a question from an earlier
/// connection, or to one that was withdrawn, is only remembered. A no also ends a round that runs meanwhile.
public struct AuthPrompt: Hashable, Sendable {
  public let relay: RelayURL
  public let account: PublicKey
  /// The connection generation the question was asked on.
  public let connection: Int
  /// Counts the questions of this machine, from 1: two questions on one connection are never the same prompt.
  public let number: Int

  public init(relay: RelayURL, account: PublicKey, connection: Int, number: Int) {
    self.relay = relay
    self.account = account
    self.connection = connection
    self.number = number
  }
}

/// NIP-42 AUTH for one relay and account (decisions R13 and S3).
///
/// - A challenge alone never answers or prompts: it is only remembered (the latest one wins).
/// - After a refusal with `auth-required` (CLOSED or OK, reported by the request machine, which holds the refused
///   messages): an allowed relay (own relay, or a remembered yes) is authenticated silently with the latest
///   challenge; a relay with no remembered answer asks the user (`AuthPrompt`), and the answer is remembered for this
///   relay and account; a remembered no ends the held messages.
/// - Questions: at most one open per relay and account. The connection dropping leaves it open, but its answer is then
///   only remembered; a refusal on a later connection withdraws it and asks again for that connection. A question
///   that no longer applies (permission given or refused elsewhere, the signer removed) is withdrawn.
/// - Answers: one counts only for this relay and account. A no ends a round already running, also a no to a question
///   withdrawn since; a yes to a withdrawn question is only remembered, and not even that once a newer question was
///   answered.
/// - The permission and the signer are checked again at every sign command and before a signed event is sent, not only
///   when the round starts.
/// - After `OK true` for our AUTH event the held messages are replayed (the request machine replays each once, so a
///   message refused only after the OK, sent before it, is replayed too); anything else ends them, and a failed round
///   (`OK false`, a timeout, a signer failure) is not tried again on the same connection until the user tries again
///   (`retry`) or the signer is replaced or added.
/// - Without a signer the relay is reported as a route that cannot serve this account. Every context update rechecks
///   the signer: removed while signing (or waiting for a challenge), the round ends, the held messages fail and an
///   outstanding signature is never sent; removed while the question is open, the question is withdrawn, the held
///   messages fail, and a later answer is only remembered. `sign()` itself refuses without a signer. Replaced while
///   signing, the old signer's round ends at once and the new one is asked for the messages held.
/// - A relay whose AUTH the user or the relay refused is reported like one without a signer: what it wants AUTH for
///   cannot be served (`routeCannotServe`). `OK false` with `rate-limited:` or `error:` refuses nobody: it fails the
///   round as a timeout does.
/// - Signing is a command: the signer lives outside RelayCore. Every signing attempt has an id bound to the current
///   connection (`AuthAttempt`); a new challenge while signing starts a new attempt. A signed event is sent only for
///   the pending attempt, only if it is exactly the pending template and only if the account signed it (the shell
///   verifies the signature); a signer failure counts only for the pending attempt. Signing has its own, longer timeout
///   (remote and biometric signers can take a while): one deadline per connection from the first signing start, which a
///   rotating challenge may re-sign within but never moves, and at most `maxSigningAttempts` attempts per connection;
///   either limit fails the round and latches. The template's `created_at` is the wall time the shell passes with its
///   inputs (`unixTime`), carried forward on the monotonic clock.
/// - The context (own relays, remembered answers, a signer) can change during the session (`updateContext`). One
///   machine serves one account: switching accounts means a new session.
public struct AuthMachine: Hashable, Sendable {
  public enum Phase: Hashable, Sendable {
    case idle
    /// Messages of this connection wait for the open question (`prompt`).
    case askingUser
    /// Allowed, but the relay has not sent a challenge yet on this connection.
    case awaitingChallenge
    case signing(AuthRequest)
    case awaitingOK(EventID)
    case authenticated
    /// A round failed on this connection; refusals end at once until it closes. `forNow`: nobody refused.
    case failed(forNow: Bool)
    case cannotServe
  }

  public enum Input: Hashable, Sendable {
    case challenge(String)
    /// A message was refused with `auth-required` and is held.
    case refused
    /// The user answered this question.
    case userAnswered(AuthPrompt, AuthAnswer)
    /// The signer's event for this attempt.
    case signed(AuthAttempt, Event)
    /// The signer could not sign for this attempt.
    case signingFailed(AuthAttempt, String)
    /// Own relays, the remembered answer or the signer changed.
    case updateContext(AuthContext)
    /// Another signer for the same account took the place of the one that may be signing.
    case signerReplaced
    /// The user tries again: a round that failed on this connection no longer keeps the next one from starting.
    case retry
    /// An OK for our AUTH event.
    case ok(EventID, accepted: Bool, reason: RelayReason)
    case disconnected
    /// The AUTH timeout fired.
    case timeout
  }

  public enum Command: Hashable, Sendable {
    case askUser(AuthPrompt)
    /// The question no longer applies (answered elsewhere, the signer removed, asked again for a newer connection):
    /// take it off the screen.
    case withdrawPrompt(AuthPrompt)
    case rememberAnswer(RelayURL, AuthAnswer)
    case sign(AuthRequest)
    case send(ClientMessage)
    case authenticated
    /// Replay the held messages (`RequestInput.replayAfterAuth`).
    case replay
    /// End the held messages (`RequestInput.failAwaitingAuth`). `forNow`: nobody refused, so a later try may get
    /// through (a timeout, a signature that failed).
    case fail(String, forNow: Bool = false)
    case routeCannotServe(RelayURL, reason: String)
    case scheduleTimeout(at: Instant)
    case cancelTimeout
  }

  struct WallClock: Hashable, Sendable {
    var unix: Int64
    var at: Instant
  }

  public let relay: RelayURL
  /// The account this machine authenticates (part of a question's identity).
  public let account: PublicKey
  public internal(set) var context: AuthContext
  public internal(set) var phase: Phase = .idle
  public internal(set) var challenge: String?
  /// AUTH events sent, for the session to route their OK here.
  public internal(set) var authEventIDs: Set<EventID> = []
  /// The open question, if any (possibly asked on an earlier connection).
  public internal(set) var prompt: AuthPrompt?
  /// The connection generation: it grows on every disconnect.
  public internal(set) var connection = 0
  /// The number of the last question asked, and the newest one answered.
  var questions = 0
  var lastAnswered = 0
  var attempts = 0
  /// Signing attempts on this connection, and when signing must be done by.
  var attemptsOnConnection = 0
  var signingDeadline: Instant?
  var timeoutScheduled = false
  /// The last wall time the shell passed, and when.
  var wallClock: WallClock?
  var now = Instant.zero
  /// How long AUTH may wait for a challenge or the relay's OK before the held messages end.
  public var timeout: Interval
  /// How long AUTH may wait for the signer, in all, per connection.
  public var signingTimeout: Interval
  /// Signing attempts per connection.
  public var maxSigningAttempts: Int

  public init(relay: RelayURL, account: PublicKey, context: AuthContext, config: AuthConfig = AuthConfig()) {
    self.relay = relay
    self.account = account
    self.context = context
    timeout = config.timeout
    signingTimeout = config.signingTimeout
    maxSigningAttempts = config.maxSigningAttempts
  }

  var permission: AuthAnswer? {
    context.isOwnRelay ? .allow : context.rememberedAnswer
  }

  var hasFailed: Bool { if case .failed = phase { true } else { false } }

  /// Waiting on the relay or the signer (not on the user, who may take as long as they like).
  var isWaiting: Bool {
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
      let deadline = if case .signing = phase, let signingDeadline { signingDeadline } else { now + timeout }
      commands.append(.scheduleTimeout(at: deadline))
    } else if !isWaiting, timeoutScheduled {
      timeoutScheduled = false
      commands.append(.cancelTimeout)
    }
    return commands
  }

  private mutating func transition(_ input: Input) -> [Command] {
    switch input {
    case .challenge(let value): return challenged(value)
    case .refused: return refused()
    case .userAnswered(let prompt, let answer): return answered(prompt, answer)
    case .signed, .signingFailed: return signerAnswered(input)
    case .ok(let id, let accepted, let reason): return relayAnswered(id, accepted: accepted, reason: reason)
    case .timeout, .disconnected: return interrupted(by: input)
    case .updateContext(let context): return contextChanged(to: context)
    case .signerReplaced: return signerReplaced()
    case .retry:
      if hasFailed { startOver() }
      return []
    }
  }
}
