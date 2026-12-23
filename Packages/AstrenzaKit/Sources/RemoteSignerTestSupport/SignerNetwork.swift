import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Synchronization

#if DEBUG
  /// Fake relays with a fake signer behind them, as a transport: whatever the client sends is answered by itself, in
  /// order. The relays keep nothing across connections, as relays treat ephemeral events.
  public final class SignerNetwork: WebSocketTransport, Sendable {
    private struct State: Sendable {
      var configs: [RelayURL: FakeRelayConfig] = [:]
      var relays: [RelayURL: FakeRelay] = [:]
      /// The one socket of each relay.
      var sockets: [RelayURL: SignerSocket] = [:]
      var down: Set<RelayURL> = []
      var signer: FakeSigner
      var opened: [RelayURL] = []
    }

    private let state: Mutex<State>

    public init(signer: FakeSigner, relays: [FakeRelayConfig]) {
      state = Mutex(State(configs: Dictionary(relays.map { ($0.url, $0) }) { $1 }, signer: signer))
    }

    public func connect(
      _ request: WebSocketRequest, events: @escaping @Sendable (TransportEvent) async -> Void
    ) -> any WebSocketConnection {
      let url = RelayURL(request.url.absoluteString)
      let socket = SignerSocket(network: self, relay: url, events: events)
      state.withLock { state in
        state.opened.append(url)
        guard !state.down.contains(url), let config = state.configs[url] else {
          socket.deliver([.closed(code: nil)])
          return
        }
        var relay = FakeRelay(config: config)
        let greeting = relay.connect()
        state.relays[url] = relay
        state.sockets[url] = socket
        socket.deliver([.opened] + greeting.map { .message($0.encoded()) })
      }
      return socket
    }

    fileprivate func received(_ text: String, on socket: SignerSocket) {
      state.withLock { state in
        let url = socket.relay
        guard state.sockets[url] === socket, let message = try? ClientMessage(json: Array(text.utf8)) else { return }
        guard let output = state.relays[url]?.receive(message) else { return }
        socket.deliver(output.messages.map { .message($0.encoded()) })
        guard case .event(let event) = message,
          output.messages.contains(where: { if case .ok(_, true, _) = $0 { true } else { false } })
        else { return }
        Self.publish(state.signer.answers(to: event), on: url, in: &state)
      }
    }

    fileprivate func closed(_ socket: SignerSocket) {
      state.withLock { state in
        if state.sockets[socket.relay] === socket { state.sockets[socket.relay] = nil }
      }
    }

    private static func publish(_ events: [Event], on url: RelayURL, in state: inout State) {
      for event in events {
        let messages = state.relays[url]?.publish(event) ?? []
        state.sockets[url]?.deliver(messages.map { .message($0.encoded()) })
      }
    }

    // MARK: - What a test does

    /// An event from somebody on every relay.
    public func publish(_ events: [Event]) {
      state.withLock { state in for url in state.sockets.keys { Self.publish(events, on: url, in: &state) } }
    }

    public func change(_ body: @Sendable (inout FakeSigner) -> Void) {
      state.withLock { body(&$0.signer) }
    }

    /// The user agreed on the page the signer wanted opened.
    public func opensPage() {
      state.withLock { state in
        let events = state.signer.opensPage()
        for url in state.sockets.keys { Self.publish(events, on: url, in: &state) }
      }
    }

    /// The relay goes away, or comes back.
    public func setDown(_ url: RelayURL, _ isDown: Bool) {
      state.withLock { state in
        if isDown { state.down.insert(url) } else { state.down.remove(url) }
        guard isDown, let socket = state.sockets.removeValue(forKey: url) else { return }
        socket.deliver([.closed(code: nil)])
      }
    }

    public var signer: FakeSigner { state.withLock { $0.signer } }

    /// The methods the signer was asked, in order.
    public var asked: [String] { signer.asked.map(\.method) }

    /// The relays with a socket now, and how often one was opened.
    public var connected: Set<RelayURL> { state.withLock { Set($0.sockets.keys) } }
    public var openings: Int { state.withLock { $0.opened.count } }

    /// The relays where the client listens now, and who authenticated there.
    public var listening: Set<RelayURL> {
      state.withLock { state in
        Set(state.sockets.keys.filter { state.relays[$0]?.subscriptions.isEmpty == false })
      }
    }
    public func authenticated(on url: RelayURL) -> Set<PublicKey> {
      state.withLock { $0.relays[url]?.authenticated ?? [] }
    }
  }

  /// One socket. What the relay says is delivered in order, each message after the one before was taken.
  final class SignerSocket: WebSocketConnection {
    let relay: RelayURL
    private let network: SignerNetwork
    private let queue: AsyncStream<TransportEvent>.Continuation

    fileprivate init(
      network: SignerNetwork, relay: RelayURL, events: @escaping @Sendable (TransportEvent) async -> Void
    ) {
      (self.network, self.relay) = (network, relay)
      let (stream, queue) = AsyncStream<TransportEvent>.makeStream()
      self.queue = queue
      Task { for await event in stream { await events(event) } }
    }

    fileprivate func deliver(_ events: [TransportEvent]) {
      for event in events { queue.yield(event) }
    }

    func send(_ text: String) { network.received(text, on: self) }

    func sendPing() { deliver([.pong]) }

    func close(code: Int) {
      network.closed(self)
      queue.finish()
    }
  }
#endif
