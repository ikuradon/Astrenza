import AstrenzaCore
import NostrKit

// The transitions of `AuthMachine`, one function per input.
extension AuthMachine {
  /// The timeout fired or the connection went away.
  mutating func interrupted(by input: Input) -> [Command] {
    if input == .timeout {
      guard isWaiting else { return [] }
      timeoutScheduled = false
      phase = .failed
      return [.fail("AUTH timed out")]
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
  /// template are ignored.
  mutating func signerAnswered(_ input: Input) -> [Command] {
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

  mutating func relayAnswered(_ id: EventID, accepted: Bool, reason: RelayReason) -> [Command] {
    guard phase == .awaitingOK(id) else { return [] }
    if accepted {
      phase = .authenticated
      return [.authenticated, .replay]
    }
    phase = .failed
    return [.fail("AUTH refused: \(reason.raw)")]
  }

  mutating func refused() -> [Command] {
    switch phase {
    case .askingUser, .awaitingChallenge, .signing, .awaitingOK:
      return []  // Already on the way; the message stays held with the others.
    case .authenticated:
      // Sent before the AUTH completed and refused only now: replayed, with no second AUTH round (a message refused
      // again after its replay is ended by the request machine).
      return [.replay]
    case .failed:
      return [.fail("AUTH failed on this connection")]
    case .cannotServe:
      return [.fail("AUTH needs a signer")]
    case .idle:
      break
    }
    guard context.hasSigner else { return withdrawPrompt() + cannotServe() }
    switch permission {
    case .allow: return withdrawPrompt() + sign()
    case .deny: return withdrawPrompt() + [.fail("AUTH not permitted for this relay")]
    case nil:
      // A question still open from an earlier connection is withdrawn before this connection's own is asked.
      let withdrawn = withdrawPrompt()
      let question = AuthPrompt(relay: relay, account: account, connection: connection)
      prompt = question
      phase = .askingUser
      return withdrawn + [.askUser(question)]
    }
  }

  /// The answer is remembered; it signs only for the question open on the connection it was asked on.
  mutating func answered(_ question: AuthPrompt, _ answer: AuthAnswer) -> [Command] {
    context.rememberedAnswer = answer
    let remember = Command.rememberAnswer(relay, answer)
    guard question == prompt else { return [remember] }  // Withdrawn, or already answered.
    prompt = nil
    guard phase == .askingUser, question.connection == connection else { return [remember] }
    guard answer == .allow else {
      phase = .idle
      return [remember, .fail("AUTH declined by the user")]
    }
    return [remember] + sign()
  }

  /// A new context applies at once: a round in progress stops if it is no longer permitted, an open question is settled
  /// by an answer given elsewhere, and a signer added to a read-only account lets the next refusal authenticate.
  mutating func contextChanged(to context: AuthContext) -> [Command] {
    self.context = context
    if !context.hasSigner { return signerRemoved() }
    switch phase {
    case .cannotServe:
      phase = .idle
    case .awaitingChallenge, .signing:
      if permission != .allow {
        phase = .idle
        return [.fail("AUTH no longer permitted")]
      }
    case .askingUser:
      if permission == .allow { return withdrawPrompt() + sign() }
      if permission == .deny {
        phase = .idle
        return withdrawPrompt() + [.fail("AUTH not permitted for this relay")]
      }
    default:
      // A question left open from an earlier connection is settled too, without signing anything.
      if permission != nil { return withdrawPrompt() }
    }
    return []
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

  mutating func cannotServe() -> [Command] {
    phase = .cannotServe
    return [.routeCannotServe(relay, reason: "AUTH required without a signer"), .fail("AUTH needs a signer")]
  }

  /// Signs with the latest challenge, or waits for one. Never without a signer.
  mutating func sign() -> [Command] {
    guard context.hasSigner else { return withdrawPrompt() + cannotServe() }
    guard let challenge else {
      phase = .awaitingChallenge
      return []
    }
    if let signingDeadline, now >= signingDeadline {
      phase = .failed
      return [.fail("AUTH timed out")]
    }
    guard attemptsOnConnection < maxSigningAttempts else {
      phase = .failed
      return [.fail("AUTH re-signed too often on this connection")]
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
