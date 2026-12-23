import AstrenzaCore
import NostrCrypto
import NostrKit
import RelayCore

/// Names one request to a wallet, in this app only.
public struct WalletRequestID: Hashable, Comparable, Sendable {
  let number: Int

  public init(_ number: Int) { self.number = number }

  public static func < (left: Self, right: Self) -> Bool { left.number < right.number }
}

/// How long a wallet is waited for.
public struct WalletLimits: Hashable, Sendable {
  /// Until a relay and the wallet's word on what it can do are there. Nothing was sent by then.
  public var reach: Interval = .seconds(25)
  /// For a payment, from when it went out: it may have to find its way first.
  public var payment: Interval = .seconds(75)
  /// A wallet that gets the payment later than this is to leave it alone. Shorter than `payment`, so that nothing
  /// begins after the app stopped to wait.
  public var expiry: Interval = .seconds(60)
  /// For everything else.
  public var answer: Interval = .seconds(20)
  /// At least this much is left when the app comes back to the front.
  public var afterPause: Interval = .seconds(15)
  /// How often a question that spends nothing is sent.
  public var attempts = 3

  public init() {}
}

/// The connection to the user's wallet (NIP-47) as a pure state machine: `(state, input, now) -> (state, [command])`,
/// like the remote signer's. It decides what is sent where, which answers count and when waiting ends. The shell
/// (`WalletLink`) owns the relays and the timer, and encrypts and signs what is sent, which takes fresh randomness.
///
/// - **A payment is sent once, to one relay.** Not again on another relay, not after a lost connection, not after a
///   silence: whether the wallet got it, only the wallet knows. Whoever asked learns whether it may have arrived.
/// - Nothing is sent before a relay both serves this app's subscription and has given the wallet's own word on what it
///   can do (its info event): the wallet meets its apps there, and that word says how to encrypt.
/// - Only an answer counts that the wallet's key signed and that names the request.
public struct WalletMachine: Sendable {
  public enum Input: Sendable {
    case ask(WalletRequestID, WalletCall)
    /// The event a request went out in.
    case made(WalletRequestID, EventID)
    /// The request could not be encrypted: nothing went out.
    case unsendable(WalletRequestID)
    /// A verified event of this app's subscription.
    case received(Event, from: RelayURL)
    /// The relay serves the subscription, or stopped to.
    case served(RelayURL)
    case unserved(RelayURL)
    /// The relay refused the event for good.
    case notTaken(EventID)
    /// The app is not running for a while, or is again.
    case paused
    case resumed
    case timer
    case close
  }

  public struct Outgoing: Hashable, Sendable {
    public let id: WalletRequestID
    public let relay: RelayURL
    public let cipher: WalletCipher
    /// To be encrypted to the wallet.
    public let text: String
    /// How long the wallet may still act on it.
    public let expiry: Interval?
  }

  public enum Command: Sendable {
    case send(Outgoing)
    case ended(WalletRequestID, Result<WalletAnswer, WalletFailure>)
    /// When `timer` is wanted next; nil for not at all.
    case schedule(Instant?)
  }

  private struct Pending: Sendable {
    let call: WalletCall
    var deadline: Instant
    var attempts = 0
    /// Where the last attempt went, while that relay is there.
    var relay: RelayURL?
    var events: Set<EventID> = []
  }

  private let connection: WalletConnection
  private let limits: WalletLimits
  private var served: Set<RelayURL> = []
  private var announcement: WalletAnnouncement?
  /// The relays that know the wallet.
  private var announcedOn: Set<RelayURL> = []
  private var pending: [WalletRequestID: Pending] = [:]
  private var isPaused = false
  private var isClosed = false
  private var scheduled: Instant?

  public init(_ connection: WalletConnection, limits: WalletLimits = WalletLimits()) {
    self.connection = connection
    self.limits = limits
  }

  /// Something is waited for.
  public var isWaiting: Bool { !pending.isEmpty }

  public mutating func handle(_ input: Input, now: Instant) -> [Command] {
    var commands: [Command] = []
    switch input {
    case .ask, .made, .unsendable, .notTaken: request(input, now: now, &commands)
    case .received(let event, let relay): received(event, from: relay, now: now, &commands)
    case .served(let relay):
      served.insert(relay)
      send(now: now, &commands)
    case .unserved(let relay):
      served.remove(relay)
      for id in inOrder where pending[id]?.relay == relay { pending[id]?.relay = nil }
      send(now: now, &commands)
    case .paused, .resumed, .timer: time(input, now: now, &commands)
    case .close:
      isClosed = true
      for id in inOrder { fail(id, .ended, &commands) }
    }
    schedule(&commands)
    return commands
  }

  /// What concerns one request.
  private mutating func request(_ input: Input, now: Instant, _ commands: inout [Command]) {
    let notSent = WalletFailure(.notTaken, mayHaveArrived: false)
    switch input {
    case .ask(let id, let call): ask(id, call, now: now, &commands)
    case .made(let id, let event): pending[id]?.events.insert(event)
    case .unsendable(let id): end(id, .failure(notSent), &commands)
    case .notTaken(let event): if let id = id(of: event) { end(id, .failure(notSent), &commands) }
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

  private var inOrder: [WalletRequestID] { pending.keys.sorted() }

  // MARK: - Asking

  private mutating func ask(_ id: WalletRequestID, _ call: WalletCall, now: Instant, _ commands: inout [Command]) {
    guard !isClosed else {
      commands.append(.ended(id, .failure(WalletFailure(.ended, mayHaveArrived: false))))
      return
    }
    pending[id] = Pending(call: call, deadline: now + limits.reach)
    send(now: now, &commands)
  }

  /// Sends what was not sent yet, and once more what spends nothing and went to a relay that is gone.
  private mutating func send(now: Instant, _ commands: inout [Command]) {
    guard let announcement,
      let relay = connection.relays.first(where: { served.contains($0) && announcedOn.contains($0) })
    else { return }
    for id in inOrder {
      guard var request = pending[id], request.relay == nil,
        request.attempts < (request.call.spends ? 1 : limits.attempts)
      else { continue }
      guard let cipher = announcement.cipher else {
        fail(id, .unknownCipher, &commands)
        continue
      }
      guard announcement.methods.contains(request.call.method) else {
        fail(id, .notOffered, &commands)
        continue
      }
      if request.attempts == 0 { request.deadline = now + (request.call.spends ? limits.payment : limits.answer) }
      request.attempts += 1
      request.relay = relay
      pending[id] = request
      commands.append(
        .send(
          Outgoing(
            id: id, relay: relay, cipher: cipher, text: request.call.text,
            expiry: request.call.spends ? limits.expiry : nil)))
    }
  }

  // MARK: - Answers

  private mutating func received(_ event: Event, from relay: RelayURL, now: Instant, _ commands: inout [Command]) {
    guard event.pubkey == connection.wallet else { return }
    switch event.kind {
    case Self.announcementKind:
      announcedOn.insert(relay)
      let new = WalletAnnouncement(event)
      if new.createdAt >= announcement?.createdAt ?? .min { announcement = new }
      send(now: now, &commands)
    case Self.answerKind:
      let named = event.tags(named: "e").compactMap { $0.value.flatMap(EventID.init(hex:)) }
      guard let id = named.lazy.compactMap(id(of:)).first, let call = pending[id]?.call else { return }
      let text = try? connection.clientKey.decrypt(event.content, from: connection.wallet)
      switch text.flatMap(WalletReply.init)?.answer(to: call) {
      case .success(let answer): end(id, .success(answer), &commands)
      case .failure(let reason): fail(id, reason, &commands)
      case nil: fail(id, .unreadable, &commands)
      }
    default: break
    }
  }

  private func id(of event: EventID) -> WalletRequestID? { pending.first { $0.value.events.contains(event) }?.key }

  private mutating func fail(_ id: WalletRequestID, _ reason: WalletFailure.Reason, _ commands: inout [Command]) {
    guard let request = pending[id] else { return }
    end(id, .failure(WalletFailure(reason, mayHaveArrived: request.attempts > 0)), &commands)
  }

  private mutating func end(
    _ id: WalletRequestID, _ result: Result<WalletAnswer, WalletFailure>, _ commands: inout [Command]
  ) {
    guard pending.removeValue(forKey: id) != nil else { return }
    commands.append(.ended(id, result))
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
      fail(id, request.attempts > 0 ? .silent : served.isEmpty ? .unreachable : .notThere, &commands)
    }
  }

  private mutating func schedule(_ commands: inout [Command]) {
    let next = isPaused ? nil : pending.values.map(\.deadline).min()
    guard next != scheduled else { return }
    scheduled = next
    commands.append(.schedule(next))
  }
}

extension WalletMachine {
  static let announcementKind = 13_194
  public static let requestKind = 23_194
  static let answerKind = 23_195

  /// What this app listens for: the wallet's word on what it can do, and its answers.
  public var filters: [Filter] {
    [
      Filter(authors: [connection.wallet], kinds: [Self.announcementKind], limit: 1),
      Filter(
        authors: [connection.wallet], kinds: [Self.answerKind],
        tagValues: ["p": [connection.clientKey.publicKey.hex]], limit: 10),
    ]
  }
}

extension WalletConnection {
  /// The request as its event: encrypted to the wallet and signed with the key of this connection, never the account's.
  package func event(of outgoing: WalletMachine.Outgoing, now: Int64) throws -> Event {
    var tags: [Tag] = [["encryption", outgoing.cipher.rawValue], ["p", wallet.hex]]
    if let expiry = outgoing.expiry { tags.append(["expiration", String(now + expiry.milliseconds / 1_000)]) }
    return try clientKey.sign(
      EventDraft(
        kind: WalletMachine.requestKind,
        content: try outgoing.cipher.encrypt(outgoing.text, with: clientKey, to: wallet),
        tags: tags, createdAt: now))
  }

  /// Signs what a relay asks to know who listens (NIP-42): the key says nothing about the account.
  package var relaySigner: any EventSigner { RelaySigner(key: clientKey) }

  private struct RelaySigner: EventSigner {
    let key: SecretKey
    var publicKey: PublicKey { key.publicKey }
    func sign(_ draft: EventDraft) async throws -> Event { try key.sign(draft) }
  }
}
