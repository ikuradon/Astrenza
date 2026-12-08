import NostrCrypto
import NostrKit
import RelayCore

// AUTH routing (decision 0002: R13, S3, S3a, the M2b-3 shell lines and the M3 entry blockers' shell line). The AUTH
// machine decides everything; the shell only carries its commands and the answers back:
//
// - One question on screen per prompt identity (the session, its incarnation and the machine's exact prompt), removed
//   when the machine withdraws that prompt or the session closes.
// - An answer goes back with the exact prompt it was asked for, to the session that asked, and only while that question
//   is open: an answer to a withdrawn, answered or unknown question is dropped.
// - A signing request goes to the signer of the session's account; its result goes back to the session that asked,
//   only while that session and that signer are still the current ones. An event signed by another key is a signing
//   failure, never sent.
// - Relay frames go back to the socket generation they came from (`transportEvent`).
//
// M2b has no signer: `AuthEventSigning` is internal and no production type conforms, so the app cannot wire one, and
// every session of a read-only account starts with `hasSigner == false`. Tests attach the test signer through
// `@testable import`. Enabling signing is M3 work, after the M3 entry blockers are fixed and a Codex gate passes.
extension RelayPool {
  func authCommand(_ command: SessionCommand, key: SessionKey, incarnation: Int) {
    switch command {
    case .askUserForAuth(let prompt):
      guard prompt.relay == key.relay, prompt.account == key.account else { return }
      if let question = questions.ask(prompt, session: key, incarnation: incarnation) { emit(.authQuestion(question)) }
    case .withdrawAuthPrompt(let prompt):
      if let id = questions.withdraw(prompt, session: key, incarnation: incarnation) {
        emit(.authQuestionWithdrawn(id))
      }
    case .signAuth(let request): sign(request, key: key, incarnation: incarnation)
    case .rememberAuthAnswer(_, let answer): emit(.authAnswerRemembered(key, answer))
    case .routeCannotServe(_, let reason): emit(.routeCannotServe(key, reason: reason))
    case .authenticated: emit(.authenticated(key))
    default: break
    }
  }

  /// The user's answer to an open AUTH question. It reaches the session that asked, with the exact prompt it asked; an
  /// answer to a question that is no longer open is dropped (false).
  @discardableResult
  public func answerAuth(_ id: AuthQuestionID, _ answer: AuthAnswer) -> Bool {
    guard let open = questions.answer(id), slots[open.session]?.incarnation == open.incarnation else {
      emit(.dropped(.answerWithoutQuestion(id)))
      return false
    }
    feed(.authAnswer(open.prompt, answer), to: open.session, incarnation: open.incarnation)
    return true
  }

  /// The AUTH questions on screen now.
  public var openAuthQuestions: [AuthQuestion] { questions.openQuestions }

  // MARK: - Signing

  private func sign(_ request: AuthRequest, key: SessionKey, incarnation: Int) {
    guard let attached = signers[key.account], attached.signer.publicKey == key.account else {
      feed(.authSigningFailed(request.attempt, "no signer for this account"), to: key, incarnation: incarnation)
      return
    }
    let signer = attached.signer
    let generation = attached.generation
    track { [weak self] in
      let result: SigningResult
      do {
        result = .signed(try await signer.signAuth(request.template))
      } catch {
        result = .failed("\(error)")
      }
      await self?.signerAnswered(result, request: request, key: key, incarnation: incarnation, generation: generation)
    }
  }

  private func signerAnswered(
    _ result: SigningResult, request: AuthRequest, key: SessionKey, incarnation: Int, generation: Int
  ) {
    guard slots[key]?.incarnation == incarnation else {
      emit(.dropped(.signerResultWithoutSession(key)))
      return
    }
    guard signers[key.account]?.generation == generation else {
      emit(.dropped(.signerResultFromReplacedSigner(key)))
      return
    }
    switch result {
    case .signed(let event):
      // Verified in full under the session's account before the session sees it (M2b-3 gate, G2): a signer that
      // claims the account but signs with another key, or returns an id that does not match its fields, fails here
      // and nothing is sent.
      guard event.pubkey == key.account else {
        feed(.authSigningFailed(request.attempt, "signed by another key"), to: key, incarnation: incarnation)
        return
      }
      let verification = EventVerifier.verify(event)
      guard verification.isValid else {
        feed(
          .authSigningFailed(request.attempt, "the signed event does not verify (\(verification))"), to: key,
          incarnation: incarnation)
        return
      }
      feed(.authSigned(request.attempt, event), to: key, incarnation: incarnation)
    case .failed(let reason):
      feed(.authSigningFailed(request.attempt, reason), to: key, incarnation: incarnation)
    }
  }

  // MARK: - Test hooks (internal: reachable only through @testable import)

  /// Attaches a signer to its account's sessions (tests only, decision 0002 M3 entry blockers).
  func attachSigner(_ signer: any AuthEventSigning) {
    signerGenerations += 1
    signers[signer.publicKey] = AttachedSigner(signer: signer, generation: signerGenerations)
    updateSigner(account: signer.publicKey)
  }

  func detachSigner(account: PublicKey) {
    guard signers.removeValue(forKey: account) != nil else { return }
    updateSigner(account: account)
  }

  private func updateSigner(account: PublicKey) {
    for key in slots.keys.sorted() where key.account == account {
      // The machine owns the context (its remembered answer included); only the signer flag changes.
      guard var context = slots[key]?.session.auth.context else { continue }
      context.hasSigner = signers[account] != nil
      feed(.authContext(context), to: key)
    }
  }
}

enum SigningResult: Sendable {
  case signed(Event)
  case failed(String)
}

/// Signs AUTH events for one account. Internal on purpose: no production type may conform in M2b (decision 0002, "M3
/// entry blockers for signing").
protocol AuthEventSigning: Sendable {
  var publicKey: PublicKey { get }
  func signAuth(_ template: AuthTemplate) async throws -> Event
}

/// A signer and when it was attached: a result from a signer that was detached or replaced since is dropped.
struct AttachedSigner: Sendable {
  let signer: any AuthEventSigning
  let generation: Int
}

/// The AUTH questions on screen, one per prompt identity: the session, its incarnation and the machine's exact prompt.
struct AuthQuestionBook {
  struct Open: Hashable, Sendable {
    let question: AuthQuestion
    let session: SessionKey
    let incarnation: Int
    let prompt: AuthPrompt
  }

  private var open: [AuthQuestionID: Open] = [:]
  private var counter: UInt64 = 0

  var openQuestions: [AuthQuestion] { open.keys.sorted().compactMap { open[$0]?.question } }

  /// A new question for this prompt, or nil when the same prompt of the same session is already on screen.
  mutating func ask(_ prompt: AuthPrompt, session: SessionKey, incarnation: Int) -> AuthQuestion? {
    guard id(of: prompt, session: session, incarnation: incarnation) == nil else { return nil }
    counter += 1
    let question = AuthQuestion(id: AuthQuestionID(value: counter), relay: session.relay, account: session.account)
    open[question.id] = Open(question: question, session: session, incarnation: incarnation, prompt: prompt)
    return question
  }

  /// Removes the question of this prompt; its id, or nil when it was not on screen.
  mutating func withdraw(_ prompt: AuthPrompt, session: SessionKey, incarnation: Int) -> AuthQuestionID? {
    guard let id = id(of: prompt, session: session, incarnation: incarnation) else { return nil }
    open[id] = nil
    return id
  }

  /// Removes and returns an open question being answered.
  mutating func answer(_ id: AuthQuestionID) -> Open? {
    open.removeValue(forKey: id)
  }

  /// Removes every question of a session (it closed).
  mutating func removeAll(session: SessionKey) -> [AuthQuestionID] {
    let ids = open.values.filter { $0.session == session }.map(\.question.id).sorted()
    for id in ids { open[id] = nil }
    return ids
  }

  private func id(of prompt: AuthPrompt, session: SessionKey, incarnation: Int) -> AuthQuestionID? {
    open.values.first { $0.session == session && $0.incarnation == incarnation && $0.prompt == prompt }?.question.id
  }
}
