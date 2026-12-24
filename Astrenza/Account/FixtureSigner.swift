#if DEBUG
  import Foundation
  import NostrCrypto
  import NostrKit
  import RelayCore
  import RelayPool
  import RemoteSigner
  import Synchronization

  /// A remote signer with the relay in front of it, both synthetic and in this process (debug builds only): the app
  /// talks to it through its real connection, encryption included, and nothing goes to the network. Its own key is the
  /// number 2 and the account's the number 1, which everybody knows.
  final class FixtureSigner: WebSocketTransport, RelayInformationFetcher {
    enum Answer: Sendable {
      /// Or decrypts.
      case signs(after: Duration)
      case wantsPage(String)
      case refuses(String)
      /// Like one that waits for its user, who does not look.
      case nothing
    }

    private struct State {
      /// The key it signs with.
      var account = FixtureData.writerKey
      /// What it does with an event of a kind.
      var answer: @Sendable (Int) -> Answer = { _ in .signs(after: .zero) }
      /// What it does when it is asked to decrypt something the account encrypted to itself.
      var reading = Answer.signs(after: .zero)
      /// The same for what somebody else wrote: it says no so many times first, like one that is not told yet that
      /// this app may read messages.
      var refusedReads = 0
      /// It says nothing at all.
      var isSilent = false
      var asked: [String] = []
      var sockets: [ObjectIdentifier: FixtureSignerSocket] = [:]
    }

    static let own = FixtureData.fixed(
      SecretKey(nsec: "nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqpqptcfk2"))
    static let secret = "fixture-secret"
    /// The kind of every message between an app and a signer.
    private static let kind = 24_133

    private let state = Mutex(State())

    /// What the app reaches it with.
    var environment: SignerEnvironment {
      let clock = SystemMonotonicClock()
      return SignerEnvironment(
        transport: self, informationFetcher: self, timerHost: TaskTimerHost(clock: clock), monotonicClock: clock,
        wallClock: SystemWallClock(), lifecycle: FixtureLifecycle())
    }

    /// Its own address, which its user would paste.
    var bunker: String { bunker(on: "relay.example.com%2Fsigner") }

    func bunker(on relay: String) -> String {
      "bunker://\(Self.own.publicKey.hex)?relay=wss%3A%2F%2F\(relay)&secret=\(Self.secret)"
    }

    /// The methods it was asked, in order.
    var asked: [String] { state.withLock { $0.asked } }
    var hasConnections: Bool { state.withLock { !$0.sockets.isEmpty } }

    func signs(with key: SecretKey) { state.withLock { $0.account = key } }
    func isSilent(_ isSilent: Bool) { state.withLock { $0.isSilent = isSilent } }
    func answers(_ answer: @escaping @Sendable (Int) -> Answer) { state.withLock { $0.answer = answer } }
    func reads(_ answer: Answer) { state.withLock { $0.reading = answer } }
    func refuses(reads count: Int) { state.withLock { $0.refusedReads = count } }

    /// Its user scanned the app's code, or opened its address on this phone.
    func scan(_ invitation: URL) {
      let items = URLComponents(url: invitation, resolvingAgainstBaseURL: false)?.queryItems
      guard let client = invitation.host().flatMap(PublicKey.init(hex:)),
        let secret = items?.first(where: { $0.name == "secret" })?.value
      else { return }
      say(["id": "fixture-scan", "result": secret], to: client, after: .seconds(1))
    }

    // MARK: - The relay

    func fetch(_ relay: RelayURL) async throws -> RelayInformationDocument { RelayInformationDocument() }

    /// Nobody listens on port 1: a signer on this device that does not run.
    func connect(
      _ request: WebSocketRequest, events: @escaping @Sendable (TransportEvent) async -> Void
    ) -> any WebSocketConnection {
      let socket = FixtureSignerSocket(signer: self, events: events)
      guard request.url.port != 1 else {
        socket.deliver(.closed(code: nil))
        return socket
      }
      state.withLock { $0.sockets[ObjectIdentifier(socket)] = socket }
      socket.deliver(.opened)
      return socket
    }

    fileprivate func closed(_ socket: FixtureSignerSocket) {
      state.withLock { $0.sockets[ObjectIdentifier(socket)] = nil }
    }

    fileprivate func received(_ text: String, on socket: FixtureSignerSocket) {
      switch try? ClientMessage(json: Array(text.utf8)) {
      case .req(let id, let filters):
        socket.listen(id, to: filters)
        socket.deliver(.message(RelayMessage.eose(subscriptionID: id, hints: nil).encoded()))
      case .close(let id): socket.listen(id, to: nil)
      case .event(let event):
        let taken = RelayMessage.ok(eventID: event.id, accepted: true, reason: RelayReason(""))
        socket.deliver(.message(taken.encoded()))
        hear(event)
      default: break
      }
    }

    // MARK: - The signer

    private struct Request: Decodable {
      let id: String
      let method: String
      let params: [String]
    }

    private struct Unsigned: Decodable {
      let kind: Int
      let content: String
      let tags: [[String]]
      let createdAt: Int64
    }

    private func hear(_ event: Event) {
      guard event.kind == Self.kind, let text = try? Self.own.decryptNIP44(event.content, from: event.pubkey),
        let request = try? JSONDecoder().decode(Request.self, from: Data(text.utf8))
      else { return }
      let (account, answer, isSilent) = state.withLock { state in
        state.asked.append(request.method)
        return (state.account, state.answer, state.isSilent)
      }
      guard !isSilent else { return }
      let client = event.pubkey
      switch request.method {
      case "connect": say(["id": request.id, "result": "ack"], to: client)
      case "get_public_key": say(["id": request.id, "result": account.publicKey.hex], to: client)
      case "nip44_encrypt", "nip44_decrypt", "nip04_decrypt":
        cipher(request, with: account, of: client)
      case "sign_event":
        guard let draft = request.params.first.flatMap(Self.draft), let signed = try? account.sign(draft) else {
          return
        }
        act(answer(draft.kind), signed.rawJSONString, for: request.id, of: client)
      default: say(["id": request.id, "error": "unknown method"], to: client)
      }
    }

    private func cipher(_ request: Request, with account: SecretKey, of client: PublicKey) {
      let encrypts = request.method == "nip44_encrypt"
      guard let person = request.params.first.flatMap(PublicKey.init(hex:)), let text = request.params.last,
        let result = try? encrypts ? account.encryptNIP44(text, to: person) : account.decrypt(text, from: person)
      else { return say(["id": request.id, "error": "invalid payload"], to: client) }
      act(encrypts ? .signs(after: .zero) : reads(of: person, account), result, for: request.id, of: client)
    }

    private func reads(of person: PublicKey, _ account: SecretKey) -> Answer {
      state.withLock { state in
        if person == account.publicKey { return state.reading }
        guard state.refusedReads > 0 else { return .signs(after: .zero) }
        state.refusedReads -= 1
        return .refuses("not allowed: nip44_decrypt")
      }
    }

    private func act(_ answer: Answer, _ result: String, for id: String, of client: PublicKey) {
      switch answer {
      case .signs(let delay): say(["id": id, "result": result], to: client, after: delay)
      case .wantsPage(let page): say(["id": id, "result": "auth_url", "error": page], to: client)
      case .refuses(let words): say(["id": id, "error": words], to: client)
      case .nothing: break
      }
    }

    private static func draft(_ json: String) -> EventDraft? {
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      guard let event = try? decoder.decode(Unsigned.self, from: Data(json.utf8)) else { return nil }
      return EventDraft(
        kind: event.kind, content: event.content, tags: event.tags.map { Tag($0) }, createdAt: event.createdAt)
    }

    private func say(_ reply: [String: String], to client: PublicKey, after delay: Duration = .zero) {
      guard let text = (try? JSONEncoder().encode(reply)).flatMap({ String(bytes: $0, encoding: .utf8) }),
        let content = try? Self.own.encryptNIP44(text, to: client),
        let event = try? Self.own.sign(
          EventDraft(
            kind: Self.kind, content: content, tags: [["p", client.hex]],
            createdAt: Int64(Date.now.timeIntervalSince1970)))
      else { return }
      Task {
        if delay > .zero { try? await Task.sleep(for: delay) }
        for socket in state.withLock({ Array($0.sockets.values) }) { socket.publish(event) }
      }
    }
  }

  /// One connection of the app. What the relay says is delivered in order, each message after the one before was taken.
  private final class FixtureSignerSocket: WebSocketConnection {
    private let signer: FixtureSigner
    private let queue: AsyncStream<TransportEvent>.Continuation
    private let subscriptions = Mutex<[String: [Filter]]>([:])

    init(signer: FixtureSigner, events: @escaping @Sendable (TransportEvent) async -> Void) {
      self.signer = signer
      let (stream, queue) = AsyncStream<TransportEvent>.makeStream()
      self.queue = queue
      Task { for await event in stream { await events(event) } }
    }

    func deliver(_ event: TransportEvent) { queue.yield(event) }

    func listen(_ id: String, to filters: [Filter]?) { subscriptions.withLock { $0[id] = filters } }

    func publish(_ event: Event) {
      let ids = subscriptions.withLock { $0.filter { $0.value.contains { $0.matches(event) } }.keys.sorted() }
      for id in ids { deliver(.message(RelayMessage.event(subscriptionID: id, event: event).encoded())) }
    }

    func send(_ text: String) { signer.received(text, on: self) }
    func sendPing() { deliver(.pong) }
    func close(code: Int) {
      signer.closed(self)
      queue.finish()
    }
  }
#endif
