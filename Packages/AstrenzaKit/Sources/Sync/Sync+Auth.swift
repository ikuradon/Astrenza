import Foundation
import NostrCrypto
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

// AUTH (NIP-42) for the account (decision 0002, R13 and S3a): its signer, the questions the user answers, the answers
// kept in the store, and the relays that authenticate without a question. The pool and its AUTH machines decide; this
// file only keeps what outlives a session.
extension Sync {
  // MARK: - App API

  /// The account's signer, or nil to take it away. Relays that could not serve the account without one are planned
  /// again and authenticate now. A signer of another account counts as none.
  public func setSigner(_ signer: (any EventSigner)?) async {
    guard !stopped else { return }
    await pool.setSigner(signer, for: account)
  }

  /// The user's answer to one of `state.authQuestions`. It is kept for this relay and account, also when the question
  /// went off the screen while they tapped.
  public func answerAuth(_ id: AuthQuestionID, _ answer: AuthAnswer) async {
    guard !stopped else { return }
    state.authQuestions.removeAll { $0.id == id }
    publish()
    await pool.answerAuth(id, answer)
  }

  /// The user tries again (a pull to refresh, Try again on a post): an AUTH that failed on an open connection no longer
  /// blocks the next one there.
  public func retryAuth() async {
    guard !stopped else { return }
    await pool.retryAuth(for: account)
  }

  /// A relay that could not serve the account can again (a changed route): it is planned again.
  public func routeUsable(_ relay: RelayURL) async {
    await enqueue(.sync(.routeUsable(relay)))
  }

  // MARK: - Pool output

  func authReport(_ event: PoolEvent) async {
    switch event {
    case .authQuestion(let question) where question.account == account: state.authQuestions.append(question)
    case .authQuestionWithdrawn(let id): state.authQuestions.removeAll { $0.id == id }
    case .authAnswerRemembered(let key, let answer) where key.account == account:
      remember(answer, for: key.relay)
      if answer == .allow { await usable(key.relay) }
    case .authenticated(let key) where key.account == account: await usable(key.relay)
    case .signerReady(account):
      // Every relay reported as unable to serve for want of a signer came before this event.
      for relay in (machine?.cannotServe ?? [:]).keys.sorted() { await usable(relay) }
    default: break
    }
  }

  /// A relay that could not serve the account may again: it is planned again.
  private func usable(_ relay: RelayURL) async {
    guard machine?.cannotServe[relay] != nil else { return }
    updateRelay(relay) { $0.cannotServe = nil }
    await feedSync(.routeUsable(relay))
  }

  // MARK: - Remembered answers

  /// The answer the user gave for the relay, in this run or an earlier one.
  func authAnswer(for relay: RelayURL) -> AuthAnswer? { knownAuthAnswers()[relay] }

  /// The answers, read from the store once. Answers that cannot be read count as not given: those relays ask again.
  private func knownAuthAnswers() -> [RelayURL: AuthAnswer] {
    if let authAnswers { return authAnswers }
    let stored = (try? store.authAnswers(account: account)) ?? [:]
    authAnswers = stored
    return stored
  }

  private func remember(_ answer: AuthAnswer, for relay: RelayURL) {
    var answers = knownAuthAnswers()
    answers[relay] = answer
    authAnswers = answers
    do {
      try store.save(answers, account: account)
    } catch {
      updateRelay(relay) { $0.notices.append("the AUTH answer was not saved: \(error)") }
    }
  }

  // MARK: - Own relays

  /// Tells the pool the account's own relays: every relay of its newest stored kind 10002, for reading or writing, else
  /// the own read relays of the discovery result in use, and those it takes direct messages on, which hand them to
  /// nobody else (NIP-17). A relay taken off the list stays the account's own until the
  /// new list got there (`moving`: entries the outbox is about to get), or one that wants AUTH would never get it, and
  /// others would go on reading the old one there.
  func updateOwnRelays(moving: [OutboxEntry] = []) async {
    updateReadRule()
    let lists = Filter(authors: [account], kinds: [RelayLists.relayListKind], limit: 1)
    let own =
      if let stored = try? store.events(matching: lists).first {
        RelayLists.entries(relayList: stored).compactMap { RouteDiscovery.usableRelay($0.url) }
      } else {
        discoveryResult?.ownReadRelays ?? []
      }
    let messages = Filter(authors: [account], kinds: [RelayLists.messageRelayKind], limit: 1)
    let inbox = Set(((try? store.events(matching: messages)) ?? []).flatMap(MessageRoutes.relays(in:)))
    outboxWork.listGoesTo = relaysWithoutList(moving)
    await pool.setOwnRelays(outboxWork.listGoesTo.union(own).union(inbox), messages: inbox, for: account)
  }

  /// After each input of the outbox: a relay that took the new relay list, or refused it, is not kept for it any more.
  func ownRelaysFollowOutbox() async {
    if relaysWithoutList() != outboxWork.listGoesTo { await updateOwnRelays() }
  }

  /// The relays a relay list of the account is still to be sent to.
  private func relaysWithoutList(_ moving: [OutboxEntry] = []) -> Set<RelayURL> {
    let lists = (Array(outbox.entries.values) + moving).filter { $0.event.kind == RelayLists.relayListKind }
    return Set(lists.flatMap(\.relays).filter { $0.progress == .waiting }.map(\.relay))
      .filter { !BootstrapRelays.isIndex($0) }
  }

  /// The account's relay lists may have changed with these events (they are stored already).
  func relayListsReceived(_ events: [Event]) async {
    let kinds = [RelayLists.relayListKind, RelayLists.messageRelayKind]
    guard events.contains(where: { kinds.contains($0.kind) && $0.pubkey == account }) else { return }
    await updateOwnRelays()
  }
}

/// The account's AUTH answers, as JSON in the store's `account_settings` table: relay URL to `allow` or `deny`.
extension GRDBStore {
  static let authAnswersName = "auth-answers"

  func authAnswers(account: PublicKey) throws -> [RelayURL: AuthAnswer] {
    guard let data = try accountSettings(name: Self.authAnswersName, account: account) else { return [:] }
    var answers: [RelayURL: AuthAnswer] = [:]
    for (url, answer) in try JSONDecoder().decode([String: String].self, from: data) {
      guard let relay = RelayURL(normalizing: url), let answer = AuthAnswer(rawValue: answer) else { continue }
      answers[relay] = answer
    }
    return answers
  }

  func save(_ answers: [RelayURL: AuthAnswer], account: PublicKey) throws {
    let stored = Dictionary(uniqueKeysWithValues: answers.map { ($0.key.string, $0.value.rawValue) })
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    try saveAccountSettings(try encoder.encode(stored), name: Self.authAnswersName, account: account)
  }
}
