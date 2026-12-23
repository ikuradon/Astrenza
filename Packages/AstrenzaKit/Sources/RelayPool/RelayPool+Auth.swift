import NostrCrypto
import NostrKit
import RelayCore

// AUTH routing (decision 0002: R13, S3, S3a and "M3 entry blockers for signing"). The AUTH machine decides everything;
// the shell only carries its commands and the answers back:
//
// - One question on screen per prompt identity (the session, its incarnation and the machine's exact prompt), removed
//   when the machine withdraws that prompt or the session closes.
// - An answer goes back with the exact prompt it was asked for, to the session that asked. A late answer to a withdrawn
//   question goes there too, and the machine only remembers a yes and stops at a no; when that session closed, the
//   answer is remembered for the relay and account all the same.
// - A signing request goes to the signer of the session's account; its result goes back to the session that asked,
//   only while that session and that signer are still the current ones. Only the event asked for, signed by the account
//   with a signature that verifies, reaches the session: anything else is a signing failure, never sent.
// - Relay frames go back to the socket generation they came from (`transportEvent`).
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

  // MARK: - Questions

  /// The user's answer to an AUTH question. It reaches the session that asked, with the exact prompt it asked, also when
  /// the question was withdrawn meanwhile: then a yes is only remembered, and a no also ends a round that runs there.
  /// The answer to a question of a closed session is remembered too. False when it counts for nothing
  /// (`PoolDrop.answerWithoutQuestion`).
  @discardableResult
  public func answerAuth(_ id: AuthQuestionID, _ answer: AuthAnswer) -> Bool {
    // Tasks may bring two answers in another order than they were given: a yes to an older question never takes the
    // place of the answer to a newer one.
    guard let asked = questions.answer(id), answer == .deny || !isAnswered(after: id, asked.session) else {
      emit(.dropped(.answerWithoutQuestion(id)))
      return false
    }
    let key = asked.session
    authAnswers[key] = GivenAuthAnswer(answer: answer, question: max(id, authAnswers[key]?.question ?? id))
    if slots[key]?.incarnation == asked.incarnation {
      feed(.authAnswer(asked.prompt, answer), to: key, incarnation: asked.incarnation)
      return true
    }
    emit(.authAnswerRemembered(key, answer))
    // A later session of the same relay and account hears a no at once. A yes must not answer the question it asks.
    if answer == .deny || slots[key]?.session.auth.prompt == nil { updateContext(key) { $0.rememberedAnswer = answer } }
    return true
  }

  /// A newer question of this relay and account was answered.
  private func isAnswered(after id: AuthQuestionID, _ key: SessionKey) -> Bool {
    authAnswers[key].map { $0.question > id } ?? false
  }

  /// The AUTH questions on screen now.
  public var openAuthQuestions: [AuthQuestion] { questions.openQuestions }

  /// The user tries again: an AUTH that failed on an open connection of the account no longer blocks the next one there.
  public func retryAuth(for account: PublicKey) {
    for key in slots.keys.sorted() where key.account == account { feed(.authRetry, to: key) }
  }

  // MARK: - The account

  /// The account's signer, or nil to take it away: its sessions authenticate with it from now on, the open ones
  /// included. Taking it away or replacing it ends what the old one was signing at once. One of another account counts
  /// as none.
  public func setSigner(_ signer: (any EventSigner)?, for account: PublicKey) {
    let signer = signer?.publicKey == account ? signer : nil
    let hadSigner = signers[account] != nil
    guard hadSigner || signer != nil else { return }
    signerGenerations += 1
    signers[account] = signer.map { AttachedSigner(signer: $0, generation: signerGenerations) }
    for key in slots.keys.sorted() where key.account == account {
      if hadSigner, signer != nil {
        feed(.authSignerReplaced, to: key)
      } else {
        updateContext(key) { $0.hasSigner = signer != nil }
      }
    }
    if signer != nil { emit(.signerReady(account)) }
  }

  /// The account's own relays, read and write ones: they authenticate without a question (R13), whatever role their
  /// session was opened with. Every other relay asks once. `messages`: those of them it takes direct messages on, where
  /// reads of messages wait for AUTH once the relay sent a challenge (`RelaySession`).
  public func setOwnRelays(_ relays: Set<RelayURL>, messages: Set<RelayURL> = [], for account: PublicKey) {
    guard ownRelays[account] != relays || messageRelays[account] != messages else { return }
    ownRelays[account] = relays
    messageRelays[account] = messages
    for key in slots.keys.sorted() where key.account == account {
      updateContext(key) {
        $0.isOwnRelay = relays.contains(key.relay)
        $0.isMessageRelay = messages.contains(key.relay)
      }
    }
  }

  /// Changes one part of what a session's AUTH machine knows. The machine owns the context: the rest stays.
  private func updateContext(_ key: SessionKey, _ change: (inout AuthContext) -> Void) {
    guard let old = slots[key]?.session.auth.context else { return }
    var context = old
    change(&context)
    if context != old { feed(.authContext(context), to: key) }
  }

  // MARK: - Signing

  private func sign(_ request: AuthRequest, key: SessionKey, incarnation: Int) {
    guard let attached = signers[key.account] else {
      feed(.authSigningFailed(request.attempt, "no signer for this account"), to: key, incarnation: incarnation)
      return
    }
    let template = request.template
    let draft = EventDraft(
      kind: template.kind, content: template.content, tags: template.tags, createdAt: template.createdAt)
    track { [weak self] in
      let result: SigningResult
      do {
        let event = try await attached.signer.sign(draft)
        result =
          draft.isSigned(as: event, by: key.account)
          ? .signed(event) : .failed("the signer did not return this event signed by the account")
      } catch {
        result = .failed("\(error)")
      }
      await self?.signerAnswered(
        result, request: request, key: key, incarnation: incarnation, generation: attached.generation)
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
    case .signed(let event): feed(.authSigned(request.attempt, event), to: key, incarnation: incarnation)
    case .failed(let reason):
      feed(.authSigningFailed(request.attempt, reason), to: key, incarnation: incarnation)
    }
  }
}

enum SigningResult: Sendable {
  case signed(Event)
  case failed(String)
}

/// A signer and when it was attached: a result from a signer that was taken away or replaced since is dropped.
struct AttachedSigner: Sendable {
  let signer: any EventSigner
  let generation: Int
}

/// The user's newest answer for a relay and account, and the newest question answered there.
struct GivenAuthAnswer: Sendable {
  let answer: AuthAnswer
  let question: AuthQuestionID
}

/// The AUTH questions on screen, one per prompt identity (the session, its incarnation and the machine's exact prompt),
/// and the ones withdrawn lately, whose answers may still come.
struct AuthQuestionBook {
  struct Asked: Hashable, Sendable {
    let question: AuthQuestion
    let session: SessionKey
    let incarnation: Int
    let prompt: AuthPrompt
  }

  /// Withdrawn questions kept at most: an answer is late by moments, not by this many questions.
  static let withdrawnLimit = 64

  private var open: [AuthQuestionID: Asked] = [:]
  /// Oldest first.
  private var withdrawn: [Asked] = []
  private var counter: UInt64 = 0

  var openQuestions: [AuthQuestion] { open.keys.sorted().compactMap { open[$0]?.question } }

  /// A new question for this prompt, or nil when the same prompt of the same session is already on screen.
  mutating func ask(_ prompt: AuthPrompt, session: SessionKey, incarnation: Int) -> AuthQuestion? {
    guard id(of: prompt, session: session, incarnation: incarnation) == nil else { return nil }
    counter += 1
    let question = AuthQuestion(id: AuthQuestionID(value: counter), relay: session.relay, account: session.account)
    open[question.id] = Asked(question: question, session: session, incarnation: incarnation, prompt: prompt)
    return question
  }

  /// Takes the question of this prompt off the screen; its id, or nil when it was not there.
  mutating func withdraw(_ prompt: AuthPrompt, session: SessionKey, incarnation: Int) -> AuthQuestionID? {
    guard let id = id(of: prompt, session: session, incarnation: incarnation) else { return nil }
    withdraw(id)
    return id
  }

  /// Removes and returns the question being answered, open or withdrawn: each is answered once.
  mutating func answer(_ id: AuthQuestionID) -> Asked? {
    if let asked = open.removeValue(forKey: id) { return asked }
    return withdrawn.firstIndex { $0.question.id == id }.map { withdrawn.remove(at: $0) }
  }

  /// Takes every question of a session off the screen (it closed).
  mutating func withdrawAll(session: SessionKey) -> [AuthQuestionID] {
    let ids = open.values.filter { $0.session == session }.map(\.question.id).sorted()
    for id in ids { withdraw(id) }
    return ids
  }

  private mutating func withdraw(_ id: AuthQuestionID) {
    guard let asked = open.removeValue(forKey: id) else { return }
    withdrawn.append(asked)
    if withdrawn.count > Self.withdrawnLimit { withdrawn.removeFirst() }
  }

  private func id(of prompt: AuthPrompt, session: SessionKey, incarnation: Int) -> AuthQuestionID? {
    open.values.first { $0.session == session && $0.incarnation == incarnation && $0.prompt == prompt }?.question.id
  }
}
