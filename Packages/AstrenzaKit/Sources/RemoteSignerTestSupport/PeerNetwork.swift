import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Synchronization

#if DEBUG
  /// Somebody behind relays who answers what they are sent: a remote signer, or a wallet.
  public protocol FakePeer: Sendable {
    /// Their answers to `event`; none to one they cannot read.
    mutating func answers(to event: Event) -> [Event]
  }

  extension FakeSigner: FakePeer {}
  public typealias SignerNetwork = PeerNetwork<FakeSigner>

  /// Fake relays with a peer behind them, as a transport: whatever the client sends is answered by itself, in order. The
  /// relays keep nothing across connections but `stored`, as relays treat ephemeral events.
  public final class PeerNetwork<Peer: FakePeer>: WebSocketTransport, Sendable {
    private struct State: Sendable {
      var configs: [RelayURL: FakeRelayConfig] = [:]
      var relays: [RelayURL: FakeRelay] = [:]
      /// The one socket of each relay.
      var sockets: [RelayURL: PeerSocket] = [:]
      var down: Set<RelayURL> = []
      /// The relays that go away with the next event, before they say that they have it.
      var dropping: Set<RelayURL> = []
      var stored: [RelayURL: [Event]]
      var peer: Peer
      var opened: [RelayURL] = []
    }

    private let state: Mutex<State>

    /// `stored` is what a relay has for whoever connects.
    public init(_ peer: Peer, relays: [FakeRelayConfig], stored: [RelayURL: [Event]] = [:]) {
      state = Mutex(State(configs: Dictionary(relays.map { ($0.url, $0) }) { $1 }, stored: stored, peer: peer))
    }

    public func connect(
      _ request: WebSocketRequest, events: @escaping @Sendable (TransportEvent) async -> Void
    ) -> any WebSocketConnection {
      let url = RelayURL(request.url.absoluteString)
      let socket = PeerSocket(network: self, relay: url, events: events)
      state.withLock { state in
        state.opened.append(url)
        guard !state.down.contains(url), let config = state.configs[url] else {
          socket.deliver([.closed(code: nil)])
          return
        }
        var relay = FakeRelay(config: config, events: state.stored[url] ?? [])
        let greeting = relay.connect()
        state.relays[url] = relay
        state.sockets[url] = socket
        socket.deliver([.opened] + greeting.map { .message($0.encoded()) })
      }
      return socket
    }

    func received(_ text: String, on socket: PeerSocket) {
      state.withLock { state in
        let url = socket.relay
        guard state.sockets[url] === socket, let message = try? ClientMessage(json: Array(text.utf8)) else { return }
        guard let output = state.relays[url]?.receive(message) else { return }
        if case .event(let event) = message, state.dropping.remove(url) != nil {
          _ = state.peer.answers(to: event)
          state.sockets[url] = nil
          socket.deliver([.closed(code: nil)])
          return
        }
        socket.deliver(output.messages.map { .message($0.encoded()) })
        guard case .event(let event) = message,
          output.messages.contains(where: { if case .ok(_, true, _) = $0 { true } else { false } })
        else { return }
        Self.publish(state.peer.answers(to: event), on: url, in: &state)
      }
    }

    func closed(_ socket: PeerSocket) {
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

    public func change(_ body: @Sendable (inout Peer) -> Void) {
      state.withLock { body(&$0.peer) }
    }

    /// What the peer says of itself, on every relay.
    fileprivate func says(_ body: @Sendable (inout Peer) -> [Event]) {
      state.withLock { state in
        let events = body(&state.peer)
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

    /// The relay passes the next event on and is gone before it says so; it comes back at the next try.
    public func dropAtNextEvent(on url: RelayURL) { state.withLock { _ = $0.dropping.insert(url) } }

    public var peer: Peer { state.withLock { $0.peer } }

    /// The relays with a socket now, and how often one was opened.
    public var connected: Set<RelayURL> { state.withLock { Set($0.sockets.keys) } }
    public var openings: Int { state.withLock { $0.opened.count } }
    public func openings(of url: RelayURL) -> Int { state.withLock { $0.opened.count { $0 == url } } }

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

  extension PeerNetwork where Peer == FakeSigner {
    public convenience init(signer: FakeSigner, relays: [FakeRelayConfig]) { self.init(signer, relays: relays) }

    /// The user agreed on the page the signer wanted opened.
    public func opensPage() { says { $0.opensPage() } }

    public var signer: FakeSigner { peer }

    /// The methods the signer was asked, in order.
    public var asked: [String] { signer.asked.map(\.method) }
  }

  /// What a socket needs of its network.
  protocol PeerSockets: AnyObject, Sendable {
    func received(_ text: String, on socket: PeerSocket)
    func closed(_ socket: PeerSocket)
  }

  extension PeerNetwork: PeerSockets {}

  /// One socket. What the relay says is delivered in order, each message after the one before was taken.
  final class PeerSocket: WebSocketConnection {
    let relay: RelayURL
    private let network: any PeerSockets
    private let queue: AsyncStream<TransportEvent>.Continuation

    fileprivate init(
      network: any PeerSockets, relay: RelayURL, events: @escaping @Sendable (TransportEvent) async -> Void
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
