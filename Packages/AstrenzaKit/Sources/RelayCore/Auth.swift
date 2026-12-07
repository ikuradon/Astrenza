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

/// The unsigned NIP-42 event the signer is asked to sign: kind 22242 with the relay and challenge tags.
public struct AuthTemplate: Hashable, Sendable {
  public static let kind = 22242

  public let relay: RelayURL
  public let challenge: String

  public var kind: Int { Self.kind }
  public var tags: [Tag] { [["relay", relay.string], ["challenge", challenge]] }
  public var content: String { "" }
}

/// NIP-42 AUTH for one relay and account (decisions R13 and S3).
///
/// - A challenge alone never answers or prompts: it is only remembered (the latest one wins).
/// - After a refusal with `auth-required` (CLOSED or OK, reported by the request machine, which holds the refused
///   messages): an allowed relay (own relay, or a remembered yes) is authenticated silently with the latest
///   challenge; a relay with no remembered answer asks the user once, and the answer is remembered for this relay and
///   account; a remembered no ends the held messages.
/// - After `OK true` for our AUTH event the held messages are replayed (the request machine replays each once);
///   anything else ends them.
/// - Without a signer the relay is reported as a route that cannot serve this account.
/// - Signing is a command: the signer lives outside RelayCore.
public struct AuthMachine: Hashable, Sendable {
  public enum Phase: Hashable, Sendable {
    case idle
    case askingUser
    /// Allowed, but the relay has not sent a challenge yet on this connection.
    case awaitingChallenge
    case signing(challenge: String)
    case awaitingOK(EventID)
    case authenticated
    case cannotServe
  }

  public enum Input: Hashable, Sendable {
    case challenge(String)
    /// A message was refused with `auth-required` and is held.
    case refused
    case userAnswered(AuthAnswer)
    case signed(Event)
    case signingFailed(String)
    /// An OK for our AUTH event.
    case ok(EventID, accepted: Bool, reason: RelayReason)
    case disconnected
    /// The AUTH timeout fired.
    case timeout
  }

  public enum Command: Hashable, Sendable {
    case askUser(RelayURL)
    case rememberAnswer(RelayURL, AuthAnswer)
    case sign(AuthTemplate)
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
  /// How long AUTH may wait for a challenge, the signer or the relay's OK before the held messages end.
  public var timeout: Interval = .seconds(30)

  public init(relay: RelayURL, context: AuthContext) {
    self.relay = relay
    self.context = context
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

  public mutating func handle(_ input: Input, now: Instant) -> [Command] {
    let before = phase
    var commands = transition(input)
    if isWaiting, phase != before || !timeoutScheduled {
      timeoutScheduled = true
      commands.append(.scheduleTimeout(at: now + timeout))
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
      guard phase == .awaitingChallenge else { return [] }
      return sign()
    case .refused: return refused()
    case .userAnswered(let answer): return answered(answer)
    case .signed, .signingFailed: return signerAnswered(input)
    case .ok(let id, let accepted, let reason): return relayAnswered(id, accepted: accepted, reason: reason)
    case .timeout, .disconnected: return interrupted(by: input)
    }
  }

  /// The timeout fired or the connection went away.
  private mutating func interrupted(by input: Input) -> [Command] {
    if input == .timeout {
      guard isWaiting else { return [] }
      timeoutScheduled = false
      phase = .idle
      return [.fail("AUTH timed out")]
    }
    challenge = nil
    switch phase {
    case .cannotServe: break
    case .askingUser: answerOnly = true
    default: phase = .idle
    }
    return []
  }

  private mutating func signerAnswered(_ input: Input) -> [Command] {
    guard case .signing = phase else { return [] }
    guard case .signed(let event) = input else {
      phase = .idle
      if case .signingFailed(let reason) = input { return [.fail("signing failed: \(reason)")] }
      return []
    }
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
    phase = .idle
    return [.fail("AUTH refused: \(reason.raw)")]
  }

  private mutating func refused() -> [Command] {
    switch phase {
    case .askingUser where !answerOnly, .awaitingChallenge, .signing, .awaitingOK:
      return []  // Already on the way; the message stays held with the others.
    case .authenticated:
      // Refused although authenticated: no second AUTH round for it.
      return [.fail("refused after AUTH")]
    case .cannotServe:
      return [.fail("AUTH needs a signer")]
    case .idle, .askingUser:
      break
    }
    guard context.hasSigner else {
      phase = .cannotServe
      return [.routeCannotServe(relay, reason: "AUTH required without a signer"), .fail("AUTH needs a signer")]
    }
    switch permission {
    case .allow: return sign()
    case .deny: return [.fail("AUTH not permitted for this relay")]
    case nil:
      if phase == .askingUser {
        answerOnly = false  // The question is still open; its answer now applies to this refusal.
        return []
      }
      phase = .askingUser
      return [.askUser(relay)]
    }
  }

  private mutating func answered(_ answer: AuthAnswer) -> [Command] {
    guard phase == .askingUser else { return [] }
    context.rememberedAnswer = answer
    let remember = Command.rememberAnswer(relay, answer)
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

  /// Signs with the latest challenge, or waits for one.
  private mutating func sign() -> [Command] {
    guard let challenge else {
      phase = .awaitingChallenge
      return []
    }
    phase = .signing(challenge: challenge)
    return [.sign(AuthTemplate(relay: relay, challenge: challenge))]
  }
}
