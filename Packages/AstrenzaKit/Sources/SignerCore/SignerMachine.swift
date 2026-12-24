import AstrenzaCore
import Foundation
import NostrCrypto
import NostrKit
import RelayCore
import SyncCore

/// How long a remote signer is waited for.
public struct SignerLimits: Hashable, Sendable {
  /// From when a request went out: a person may have to find the signer and confirm.
  public var answer: Interval = .seconds(120)
  /// The same for what the signer answers by itself.
  public var check: Interval = .seconds(20)
  /// While none of its relays is reached.
  public var reach: Interval = .seconds(25)
  /// The same for a signer on this device, where a try fails at once: several of them fit in.
  public var reachOnThisDevice: Interval = .seconds(10)
  /// The longest wait between two of these tries. The app says to open the signer, so it has to find it soon after, and
  /// a try there costs nobody anything.
  public var retryOnThisDevice: Interval = .seconds(2)
  /// Once the signer wants a page opened.
  public var page: Interval = .minutes(5)
  /// At least this much is left when the app comes back to the front.
  public var afterPause: Interval = .seconds(30)
  /// How often one request is sent to one relay.
  public var attempts = 3
  /// For how long a signer on this device gets the same event again after a reconnect. A signer refuses one that is
  /// old, many after ten minutes.
  public var sameEvent: Interval = .minutes(5)

  public init() {}
}

/// The connection to one remote signer (NIP-46) as a pure state machine: `(state, input, now) -> (state, [command])`,
/// like the relay machines. It decides what is sent where, which answers count and when waiting ends. The shell
/// (`SignerLink`) owns the relays and the timer, and encrypts what is sent, since that takes fresh randomness.
///
/// - **Only the signer's own key counts.** An answer from another key, one that does not decrypt, and one to a request
///   nobody waits for are ignored. While the signer is not known yet (`nostrconnect://`), the only thing that counts is
///   an answer that returns the secret; its author is the signer from then on.
/// - Answers are ephemeral events: a relay hands them only to who listens at that moment. So a request goes only to
///   relays that serve this app's subscription, and is asked again on one that was lost since. Not `connect`, whose
///   secret counts once: whether that arrived shows when the signer names its account.
/// - A signer on this device gets the same event again, not another one: its question to the user is still open there,
///   and it answers an event it knows without a second question.
/// - One question at a time: the pages the signer wants opened wait in line, and their requests go on waiting.
public struct SignerMachine: Sendable {
  public enum Input: Sendable {
    case ask(SignerRequestID, SignerCall)
    case cancel(SignerRequestID)
    /// A verified event of this app's subscription.
    case received(Event)
    /// The relay serves the subscription, or stopped to.
    case served(RelayURL)
    case unserved(RelayURL)
    /// The relay refused the request for good.
    case notTaken(SignerRequestID, by: RelayURL)
    /// The request cannot be encrypted: it is too long.
    case unsendable(SignerRequestID)
    case relays([RelayURL])
    case answerPage(SignerPage, open: Bool)
    /// The app is not running for a while, or is again.
    case paused
    case resumed
    case timer
    case close
  }

  public struct Outgoing: Hashable, Sendable {
    public let id: SignerRequestID
    /// Counts from 1. One attempt is one event, whatever the number of relays: a signer that sees an event twice
    /// answers it once.
    public let attempt: Int
    public let signer: PublicKey
    /// To be encrypted to `signer`.
    public let text: String
  }

  public enum Command: Sendable {
    case send(Outgoing, on: [RelayURL])
    case ended(SignerRequestID, Result<SignerAnswer, SignerFailure>)
    /// The signer that returned the secret.
    case found(PublicKey)
    /// The page to ask the user about now, or none any more.
    case page(SignerPage?)
    /// When `timer` is wanted next; nil for not at all.
    case schedule(Instant?)
  }

  struct Pending: Sendable {
    let call: SignerCall
    let sequence: Int
    var deadline: Instant
    var attempt = 0
    /// When the current attempt was made.
    var askedAt = Instant.zero
    /// The last attempt each relay got.
    var sentOn: [RelayURL: Int] = [:]
    /// Older signers and some relays do not take a text of this length (NIP-44 before June 2026).
    var isLong = false
    var refusedBy: Set<RelayURL> = []
    /// The page the user has to be asked about.
    var page: SignerPage?
    /// The page the user agreed to: the signer may name it again, and it is asked about once.
    var openedPage: SignerPage?
  }

  let clientKey: SecretKey
  let limits: SignerLimits
  /// Known from a bunker address or a kept connection, else learned by the secret.
  public private(set) var signer: PublicKey?
  private var secret: ConnectionSecret?
  private var relays: Set<RelayURL>
  private var served: Set<RelayURL> = []
  private var pending: [SignerRequestID: Pending] = [:]
  private var sequence = 0
  private var shownPage: SignerPage?
  private var isPaused = false
  private var isClosed = false
  private var scheduled: Instant?

  /// For a signer whose key is known.
  public init(clientKey: SecretKey, signer: PublicKey, relays: [RelayURL], limits: SignerLimits = SignerLimits()) {
    self.clientKey = clientKey
    self.signer = signer
    self.relays = Set(relays)
    self.limits = limits
  }

  /// For whatever signer answers `invitation` with its secret.
  public init(clientKey: SecretKey, invitation: SignerInvitation, limits: SignerLimits = SignerLimits()) {
    self.clientKey = clientKey
    secret = invitation.secret
    relays = Set(invitation.relays)
    self.limits = limits
  }

  /// Something is waited for: a request, or the signer itself.
  public var isWaiting: Bool { !isClosed && (!pending.isEmpty || signer == nil) }

  public mutating func handle(_ input: Input, now: Instant) -> [Command] {
    var commands: [Command] = []
    switch input {
    case .ask, .cancel, .notTaken, .unsendable, .answerPage: caller(input, now: now, &commands)
    case .received(let event): received(event, now: now, &commands)
    case .served(let relay): serve(relay, now: now, &commands)
    case .unserved(let relay): served.remove(relay)
    case .relays(let new):
      relays = Set(new)
      served.formIntersection(relays)
    case .paused, .resumed, .timer: time(input, now: now, &commands)
    case .close:
      isClosed = true
      for id in inOrder { end(id, .failure(.ended), &commands) }
    }
    showPage(&commands)
    schedule(&commands)
    return commands
  }

  /// What concerns one request, or the page it waits for.
  private mutating func caller(_ input: Input, now: Instant, _ commands: inout [Command]) {
    switch input {
    case .ask(let id, let call): ask(id, call, now: now, &commands)
    case .cancel(let id): end(id, .failure(.ended), &commands)
    case .notTaken(let id, let relay): refuse(id, by: relay, &commands)
    case .unsendable(let id): end(id, .failure(.tooLong), &commands)
    case .answerPage(let page, let open): answer(page, open: open, now: now, &commands)
    default: break
    }
  }

  private mutating func time(_ input: Input, now: Instant, _ commands: inout [Command]) {
    switch input {
    case .paused: isPaused = true
    case .resumed: resume(now: now)
    case .timer: expire(now: now, &commands)
    default: break
    }
  }

  private var inOrder: [SignerRequestID] {
    pending.sorted { $0.value.sequence < $1.value.sequence }.map(\.key)
  }

  // MARK: - Asking

  private mutating func ask(_ id: SignerRequestID, _ call: SignerCall, now: Instant, _ commands: inout [Command]) {
    guard !isClosed else {
      commands.append(.ended(id, .failure(.ended)))
      return
    }
    sequence += 1
    let reach = isOnThisDevice ? limits.reachOnThisDevice : limits.reach
    pending[id] = Pending(call: call, sequence: sequence, deadline: now + reach)
    send(id, on: served, now: now, &commands)
  }

  private mutating func serve(_ relay: RelayURL, now: Instant, _ commands: inout [Command]) {
    guard relays.contains(relay), served.insert(relay).inserted else { return }
    for id in inOrder { send(id, on: [relay], now: now, &commands) }
  }

  /// Sends the request to relays that began to serve this app, or serve it already. One that had the current attempt was
  /// lost since, and the answer may be lost with it, so the next attempt goes there. One that had an older attempt, or
  /// none, gets the current one: a signer behind several relays is not asked once per relay.
  private mutating func send(
    _ id: SignerRequestID, on relays: Set<RelayURL>, now: Instant, _ commands: inout [Command]
  ) {
    guard var request = pending[id], let signer, !relays.isEmpty else { return }
    let isRepeated = relays.contains { request.sentOn[$0] == request.attempt }
    let isSameEvent = isOnThisDevice && now - request.askedAt < limits.sameEvent
    let isNext = request.attempt == 0 || (isRepeated && !isSameEvent)
    guard !isNext || request.attempt < limits.attempts else { return }
    if request.attempt == 0 {
      request.deadline = now + (request.call.needsNobody ? limits.check : limits.answer)
    }
    if isNext { (request.attempt, request.askedAt) = (request.attempt + 1, now) }
    for relay in relays { request.sentOn[relay] = request.attempt }
    let text =
      request.attempt == 1 || request.call.mayBeAskedAgain
      ? request.call.message(id: id.text, signer: signer)
      : SignerCall.account.message(id: Self.checkID(id), signer: signer)
    request.isLong = text.utf8.count > Self.longText
    pending[id] = request
    let outgoing = Outgoing(id: id, attempt: request.attempt, signer: signer, text: text)
    commands.append(.send(outgoing, on: relays.sorted()))
  }

  /// Names the question for the account that stands for a `connect` whose answer may be lost.
  private static func checkID(_ id: SignerRequestID) -> String { id.text + "-check" }

  private mutating func refuse(_ id: SignerRequestID, by relay: RelayURL, _ commands: inout [Command]) {
    guard var request = pending[id] else { return }
    request.refusedBy.insert(relay)
    pending[id] = request
    guard request.refusedBy.isSuperset(of: relays) else { return }
    end(id, .failure(request.isLong ? .tooLong : notTaken(request.call)), &commands)
  }

  // MARK: - Answers

  private mutating func received(_ event: Event, now: Instant, _ commands: inout [Command]) {
    guard !isClosed, event.kind == Self.kind, signer == nil || event.pubkey == signer,
      let text = try? clientKey.decryptNIP44(event.content, from: event.pubkey), let reply = SignerReply(text)
    else { return }
    guard signer != nil else {
      guard reply.error == nil, let result = reply.result, secret?.isSame(as: result) == true else { return }
      signer = event.pubkey
      secret = nil
      commands.append(.found(event.pubkey))
      for id in inOrder { send(id, on: served, now: now, &commands) }
      return
    }
    let id = SignerRequestID(reply.id)
    if let request = pending[id] {
      take(reply, for: id, request, now: now, &commands)
    } else if let id = pending.keys.first(where: { Self.checkID($0) == reply.id }), reply.error == nil,
      SignerCall.account.answer(reply.result) != nil
    {
      // It names its account, so it took the `connect`. A no here may only mean that its user has not agreed yet.
      end(id, .success(.connected), &commands)
    }
  }

  private mutating func take(
    _ reply: SignerReply, for id: SignerRequestID, _ request: Pending, now: Instant, _ commands: inout [Command]
  ) {
    if reply.result == "auth_url" {
      guard let page = reply.error.flatMap(Self.page) else { return end(id, .failure(.unusablePage), &commands) }
      let deadline = now + limits.page
      pending[id]?.page = page == request.openedPage ? nil : page
      pending[id]?.deadline = deadline
    } else if let error = reply.error {
      // The answer to a `connect` may repeat its secret.
      let words: String? = if case .connect = request.call { nil } else { Self.shown(error) }
      end(id, .failure(.refused(words)), &commands)
    } else if let answer = request.call.answer(reply.result) {
      end(id, .success(answer), &commands)
    } else {
      end(id, .failure(.wrongAnswer), &commands)
    }
  }

  /// A signer's own words, on one line and short.
  private static func shown(_ error: String) -> String? {
    let line = RelayURL.displayForm(of: String(error.prefix(200))).trimmingCharacters(in: .whitespaces)
    return line.isEmpty ? nil : line
  }

  private mutating func end(
    _ id: SignerRequestID, _ result: Result<SignerAnswer, SignerFailure>, _ commands: inout [Command]
  ) {
    guard pending.removeValue(forKey: id) != nil else { return }
    commands.append(.ended(id, result))
  }

  // MARK: - Pages

  private static func page(_ text: String) -> SignerPage? {
    guard let url = URL(string: text).flatMap(PublicURL.loadable), let host = url.host(percentEncoded: true)
    else { return nil }
    return SignerPage(url: url, host: host)
  }

  private mutating func answer(_ page: SignerPage, open: Bool, now: Instant, _ commands: inout [Command]) {
    let deadline = now + limits.page
    // Every request that waits for the same page: it is asked about once.
    for id in inOrder where pending[id]?.page == page {
      guard open else {
        end(id, .failure(.declined), &commands)
        continue
      }
      pending[id]?.page = nil
      pending[id]?.openedPage = page
      pending[id]?.deadline = deadline
    }
  }

  /// The page of the oldest request that still waits for an answer about one.
  private mutating func showPage(_ commands: inout [Command]) {
    let waiting = inOrder.compactMap { pending[$0]?.page }
    // The one on the screen stays there as long as it is wanted, whoever else comes.
    let next = shownPage.flatMap { waiting.contains($0) ? $0 : nil } ?? waiting.first
    guard next != shownPage else { return }
    shownPage = next
    commands.append(.page(next))
  }

  // MARK: - Time

  private mutating func resume(now: Instant) {
    guard isPaused else { return }
    isPaused = false
    let earliest = now + limits.afterPause
    pending = pending.mapValues { request in
      var request = request
      request.deadline = max(request.deadline, earliest)
      return request
    }
  }

  private mutating func expire(now: Instant, _ commands: inout [Command]) {
    scheduled = nil
    guard !isPaused else { return }
    for id in inOrder {
      guard let request = pending[id], request.deadline <= now else { continue }
      let unreached = isOnThisDevice ? SignerFailure.notRunning : .unreachable
      end(id, .failure(request.attempt == 0 ? unreached : request.isLong ? .tooLong : .silent), &commands)
    }
  }

  private mutating func schedule(_ commands: inout [Command]) {
    let next = isPaused ? nil : pending.values.map(\.deadline).min()
    guard next != scheduled else { return }
    scheduled = next
    commands.append(.schedule(next))
  }
}

// A signer that is an app on this device.
extension SignerMachine {
  private var isOnThisDevice: Bool { SignerRelays.areOnThisDevice(relays) }

  /// Such a signer is its own relay, so the refusal is its own.
  private func notTaken(_ call: SignerCall) -> SignerFailure {
    guard isOnThisDevice else { return .notTaken }
    return if case .connect = call { .addressNotTaken } else { .notListed }
  }
}

extension SignerMachine {
  /// Requests and answers, both ephemeral.
  public static let kind = 24_133
  /// The longest text NIP-44 allowed at first, in bytes.
  static let longText = 65_535

  /// What this app listens for. No `since`: the signer's clock may be behind. A relay that keeps such events for a
  /// while gives an answer that came while this app was away.
  public var filter: Filter {
    Filter(
      authors: signer.map { [$0] }, kinds: [Self.kind], tagValues: ["p": [clientKey.publicKey.hex]], limit: 20)
  }
}
