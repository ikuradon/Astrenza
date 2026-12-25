import AstrenzaCore
import NostrKit

// The transitions of `AuthMachine`, one function per input.
extension AuthMachine {
  /// The latest challenge is the one to sign. Challenges compare by UTF-8 bytes, as the relay compares them.
  mutating func challenged(_ value: String) -> [Command] {
    challenge = value
    switch phase {
    case .awaitingChallenge: return sign()
    case .signing(let pending) where !value.utf8.elementsEqual(pending.template.challenge.utf8): return sign()
    default: return []
    }
  }

  /// The timeout fired or the connection went away.
  mutating func interrupted(by input: Input) -> [Command] {
    if input == .timeout {
      guard isWaiting else { return [] }
      timeoutScheduled = false
      phase = .failed(forNow: true)
      return [.fail(Self.timedOut, forNow: true)]
    }
    challenge = nil
    connection += 1
    attemptsOnConnection = 0
    signingDeadline = nil
    // An open question stays open, but its answer is now only remembered.
    if phase != .cannotServe { phase = .idle }
    return []
  }

  /// Answers for an earlier attempt (an older challenge or connection) and events that are not exactly the pending
  /// template signed by the account are ignored. The permission is checked again before the event is sent.
  mutating func signerAnswered(_ input: Input) -> [Command] {
    guard case .signing(let pending) = phase, pending.attempt.connection == connection else { return [] }
    if case .signingFailed(let attempt, let reason) = input {
      guard attempt == pending.attempt else { return [] }
      phase = .failed(forNow: true)
      return [.fail(Self.signingFailed + reason, forNow: true)]
    }
    guard case .signed(let attempt, let event) = input, attempt == pending.attempt, event.pubkey == account,
      pending.template.matches(event)
    else { return [] }
    if let refusal = refusalToAuthenticate() { return refusal }
    phase = .awaitingOK(event.id)
    authEventIDs.insert(event.id)
    return [.send(.auth(event))]
  }

  mutating func relayAnswered(_ id: EventID, accepted: Bool, reason: RelayReason) -> [Command] {
    guard phase == .awaitingOK(id) else { return [] }
    if accepted {
      phase = .authenticated
      return [.authenticated, .replay]
    }
    // The relay is busy or broken, which says nothing about this account: only what waits now ends.
    let isPassing = [.rateLimited, .error].contains(reason.prefix)
    phase = .failed(forNow: isPassing)
    let words = Self.refusedByRelay + reason.raw
    return isPassing ? [.fail(words, forNow: true)] : cannotAuthenticate(words)
  }

  mutating func refused() -> [Command] {
    switch phase {
    case .askingUser, .awaitingChallenge, .signing, .awaitingOK:
      return []  // Already on the way; the message stays held with the others.
    case .authenticated:
      // Sent before the AUTH completed and refused only now: replayed, with no second AUTH round (a message refused
      // again after its replay is ended by the request machine).
      return [.replay]
    case .failed(let forNow):
      return [.fail(Self.failedHere, forNow: forNow)]
    case .cannotServe:
      return cannotServe()
    case .idle:
      break
    }
    guard context.hasSigner else { return withdrawPrompt() + cannotServe() }
    switch permission {
    case .allow: return withdrawPrompt() + sign()
    case .deny: return withdrawPrompt() + cannotAuthenticate(Self.notPermitted)
    // Only what needed AUTH ends: the relay stays usable for a home plan, whose session may ask.
    case nil where !context.mayAsk: return withdrawPrompt() + [.fail(Self.notPermitted)]
    case nil:
      // A question still open from an earlier connection is withdrawn before this connection's own is asked.
      let withdrawn = withdrawPrompt()
      questions += 1
      let question = AuthPrompt(relay: relay, account: account, connection: connection, number: questions)
      prompt = question
      phase = .askingUser
      return withdrawn + [.askUser(question)]
    }
  }

  /// An answer to a question about this relay and account is remembered. A yes signs only for the question open on the
  /// connection it was asked on, and one to an older question never takes the place of the answer to a newer one. A no
  /// always counts, and ends the round running now, whichever question it answers.
  mutating func answered(_ question: AuthPrompt, _ answer: AuthAnswer) -> [Command] {
    guard question.relay == relay, question.account == account else { return [] }
    guard answer == .deny || question.number > lastAnswered else { return [] }
    lastAnswered = max(lastAnswered, question.number)
    context.rememberedAnswer = answer
    let remember = Command.rememberAnswer(relay, answer)
    let isOpen = question == prompt
    if isOpen { prompt = nil }
    guard isOpen, phase == .askingUser, question.connection == connection else {
      return [remember] + (answer == .deny ? stopRound(Self.declined) : [])
    }
    guard answer == .allow else {
      phase = .idle
      return [remember] + cannotAuthenticate(Self.declined)
    }
    return [remember] + sign()
  }

  /// A new context applies at once: a round in progress stops if it is no longer permitted, an open question is settled
  /// by an answer given elsewhere, and a signer added to a read-only account lets the next refusal authenticate.
  mutating func contextChanged(to context: AuthContext) -> [Command] {
    let old = self.context
    let oldPermission = permission
    self.context = context
    if !context.hasSigner { return signerRemoved() }
    if !old.hasSigner, phase == .cannotServe || hasFailed { startOver() }
    let declined = context.rememberedAnswer == .deny && old.rememberedAnswer != .deny
    switch phase {
    case .awaitingChallenge, .signing, .awaitingOK:
      return permission != .allow || declined ? stopRound(Self.noLongerPermitted) : []
    case .askingUser:
      // Settled only by what this update brings: a late yes to a withdrawn question is in the context already, and
      // must not answer this one.
      guard permission != oldPermission || context.isOwnRelay else { return [] }
      if permission == .allow { return withdrawPrompt() + sign() }
      if permission == .deny {
        phase = .idle
        return withdrawPrompt() + cannotAuthenticate(Self.notPermitted)
      }
    default:
      // A question left open from an earlier connection is settled too, without signing anything.
      if permission != nil { return withdrawPrompt() }
    }
    return []
  }

  /// The old signer's answer names an attempt that is no longer pending. The new signer is asked at once for what is
  /// held, and a round the old one may have failed no longer counts.
  mutating func signerReplaced() -> [Command] {
    switch phase {
    case .signing:
      startOver()
      return sign()
    case .failed: startOver()
    default: break
    }
    return []
  }

  /// The next refusal may start a round on this connection, with fresh bounds.
  mutating func startOver() {
    phase = .idle
    attemptsOnConnection = 0
    signingDeadline = nil
  }

  /// The round running now ends: nothing more is signed or sent for it, and an OK still on its way counts for nothing.
  mutating func stopRound(_ reason: String) -> [Command] {
    guard isWaiting else { return [] }
    // An own relay stays permitted: only the latch keeps this connection from starting over after a no.
    phase = permission == .allow ? .failed(forNow: true) : .idle
    return cannotAuthenticate(reason)
  }

  /// The signer is gone: a round in progress or an open question for this connection ends as cannot-serve.
  mutating func signerRemoved() -> [Command] {
    switch phase {
    case .askingUser, .awaitingChallenge, .signing:
      return withdrawPrompt() + cannotServe()
    default:
      return withdrawPrompt()
    }
  }

  mutating func withdrawPrompt() -> [Command] {
    guard let open = prompt else { return [] }
    prompt = nil
    return [.withdrawPrompt(open)]
  }

  // The reasons of `routeCannotServe`, by which a screen tells the app's own words from a relay's. A relay's stand
  // behind `refusedByRelay`, so none of them can pass for one of the others.
  public static let withoutSigner = "AUTH required without a signer"
  public static let declined = "AUTH declined by the user"
  public static let notPermitted = "AUTH not permitted for this relay"
  public static let noLongerPermitted = "AUTH no longer permitted"
  public static let refusedByRelay = "AUTH refused: "

  // The other reasons of `fail`. An event that was held for AUTH ends with them, and the outbox keeps them: their words
  // stay as they are.
  public static let needsSigner = "AUTH needs a signer"
  public static let timedOut = "AUTH timed out"
  public static let failedHere = "AUTH failed on this connection"
  public static let signedTooOften = "AUTH re-signed too often on this connection"
  public static let signingFailed = "signing failed: "

  mutating func cannotServe() -> [Command] {
    phase = .cannotServe
    return [.routeCannotServe(relay, reason: Self.withoutSigner), .fail(Self.needsSigner)]
  }

  /// The user or the relay refused: the held messages end, and what needs AUTH here cannot be served.
  func cannotAuthenticate(_ reason: String) -> [Command] {
    [.routeCannotServe(relay, reason: reason), .fail(reason)]
  }

  /// The check before every sign command and before a signed event is sent: nil while there is a signer and the relay
  /// is permitted, else the round is over with these commands.
  mutating func refusalToAuthenticate() -> [Command]? {
    guard context.hasSigner else { return withdrawPrompt() + cannotServe() }
    guard permission == .allow else {
      phase = .idle
      return withdrawPrompt() + cannotAuthenticate(Self.notPermitted)
    }
    return nil
  }

  /// Signs with the latest challenge, or waits for one. Never without a signer or the permission.
  mutating func sign() -> [Command] {
    if let refusal = refusalToAuthenticate() { return refusal }
    guard let challenge else {
      phase = .awaitingChallenge
      return []
    }
    if let signingDeadline, now >= signingDeadline {
      phase = .failed(forNow: true)
      return [.fail(Self.timedOut, forNow: true)]
    }
    guard attemptsOnConnection < maxSigningAttempts else {
      phase = .failed(forNow: true)
      return [.fail(Self.signedTooOften, forNow: true)]
    }
    attemptsOnConnection += 1
    if signingDeadline == nil { signingDeadline = now + signingTimeout }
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
