import FakeRelay
import Foundation
import NostrKit
import RelayCore
import RelayPool
import Store
import Sync
import Synchronization

@testable import Astrenza

/// A network that says what it is to whoever asks, and that those who asked before can lose.
final class FakePaths: NetworkPathSource {
  private let path: NetworkPathStatus
  private let told = Mutex<[AsyncStream<NetworkPathStatus>.Continuation]>([])

  init(_ path: NetworkPathStatus = .wifi) { self.path = path }

  func statuses() -> AsyncStream<NetworkPathStatus> {
    let (stream, continuation) = AsyncStream.makeStream(of: NetworkPathStatus.self)
    continuation.yield(path)
    told.withLock { $0.append(continuation) }
    return stream
  }

  func isLost() {
    for continuation in told.withLock({ $0 }) { continuation.yield(NetworkPathStatus(available: false)) }
  }
}

/// Fake relays that answer by themselves.
final class AnsweringRelays: WebSocketTransport, RelayInformationFetcher {
  private struct State {
    var relays: [RelayURL: FakeRelay] = [:]
    var opened: Set<RelayURL> = []
  }

  private struct Connection: WebSocketConnection {
    let network: AnsweringRelays
    let relay: RelayURL
    let events: AsyncStream<TransportEvent>.Continuation

    func send(_ text: String) {
      guard let message = try? ClientMessage(json: Array(text.utf8)) else { return }
      let answers = network.state.withLock { $0.relays[relay]?.receive(message).messages ?? [] }
      for answer in answers { events.yield(.message(answer.encoded())) }
    }

    func sendPing() { events.yield(.pong) }
    func close(code: Int) { events.finish() }
  }

  private let state: Mutex<State>

  init(_ relays: [FakeRelay]) {
    state = Mutex(State(relays: Dictionary(uniqueKeysWithValues: relays.map { ($0.config.url, $0) })))
  }

  /// Each wants AUTH before it takes an event but for the `open` ones.
  convenience init(_ relays: [RelayURL], open: Set<RelayURL> = []) {
    self.init(
      relays.map { relay in
        var config = FakeRelayConfig(url: relay)
        config.authRequiredForWrites = !open.contains(relay)
        return FakeRelay(config: config)
      })
  }

  var opened: Set<RelayURL> { state.withLock { $0.opened } }
  func relay(_ relay: RelayURL) -> FakeRelay? { state.withLock { $0.relays[relay] } }
  /// The relay has these from now on; nobody is told.
  func store(_ events: [Event], on relay: RelayURL) { state.withLock { $0.relays[relay]?.store(events) } }

  func environment(_ store: GRDBStore) -> SyncEnvironment {
    var environment = SyncEnvironment.live(store: store)
    (environment.transport, environment.informationFetcher, environment.nip05) = (self, self, FakeNIP05())
    return environment
  }

  func fetch(_ relay: RelayURL) async throws -> RelayInformationDocument { throw CocoaError(.fileNoSuchFile) }

  func connect(
    _ request: WebSocketRequest, events: @escaping @Sendable (TransportEvent) async -> Void
  ) -> any WebSocketConnection {
    let relay = RelayURL(request.url.absoluteString)
    let (stream, continuation) = AsyncStream.makeStream(of: TransportEvent.self)
    Task { for await event in stream { await events(event) } }
    let greeting = state.withLock { state in
      state.opened.insert(relay)
      return state.relays[relay]?.connect()
    }
    guard let greeting else {
      continuation.yield(.closed(code: nil))
      return Connection(network: self, relay: relay, events: continuation)
    }
    continuation.yield(.opened)
    for message in greeting { continuation.yield(.message(message.encoded())) }
    return Connection(network: self, relay: relay, events: continuation)
  }
}
