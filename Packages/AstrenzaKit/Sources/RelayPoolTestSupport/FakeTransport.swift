import Foundation
import RelayPool
import Synchronization

/// A transport for tests: it opens nothing, records what the client does, in order, and lets the test deliver events
/// to a connection (each one awaited, as the real transport does).
public final class FakeTransport: WebSocketTransport, Sendable {
  /// What the client did, in order, across every connection.
  public enum Action: Hashable, Sendable, CustomStringConvertible {
    case open(connection: Int, url: String)
    case send(connection: Int, text: String)
    case ping(connection: Int)
    case close(connection: Int, code: Int)

    public var description: String {
      switch self {
      case .open(let connection, let url): "#\(connection) open \(url)"
      case .send(let connection, let text): "#\(connection) > \(text)"
      case .ping(let connection): "#\(connection) ping"
      case .close(let connection, let code): "#\(connection) close \(code)"
      }
    }
  }

  struct State: Sendable {
    var connections: [FakeConnection] = []
    var actions: [Action] = []
  }

  private let state = Mutex(State())

  public init() {}

  public func connect(
    _ request: WebSocketRequest, events: @escaping @Sendable (TransportEvent) async -> Void
  ) -> any WebSocketConnection {
    state.withLock { state in
      let connection = FakeConnection(transport: self, index: state.connections.count, request: request, events: events)
      state.connections.append(connection)
      state.actions.append(.open(connection: connection.index, url: request.url.absoluteString))
      return connection
    }
  }

  func record(_ action: Action) {
    state.withLock { $0.actions.append(action) }
  }

  public var connections: [FakeConnection] { state.withLock { $0.connections } }

  public var actions: [Action] { state.withLock { $0.actions } }

  /// The most recent connection.
  public var latest: FakeConnection? { connections.last }

  /// Frames the client sent, in order, on every connection.
  public var sentTexts: [String] {
    actions.compactMap { if case .send(_, let text) = $0 { text } else { nil } }
  }
}

/// One fake connection. The test plays the relay: `deliver` hands an event to the pool and returns when the pool has
/// processed it.
public final class FakeConnection: WebSocketConnection, Sendable {
  public let index: Int
  public let request: WebSocketRequest
  private let transport: FakeTransport
  private let events: @Sendable (TransportEvent) async -> Void
  private let closedCode = Mutex<Int?>(nil)
  private let agreed = Mutex<MessageCompression?>(nil)

  init(
    transport: FakeTransport, index: Int, request: WebSocketRequest,
    events: @escaping @Sendable (TransportEvent) async -> Void
  ) {
    self.transport = transport
    self.index = index
    self.request = request
    self.events = events
  }

  public func send(_ text: String) {
    transport.record(.send(connection: index, text: text))
  }

  public func sendPing() {
    transport.record(.ping(connection: index))
  }

  public func close(code: Int) {
    closedCode.withLock { $0 = code }
    transport.record(.close(connection: index, code: code))
  }

  public var compression: MessageCompression? { agreed.withLock { $0 } }

  /// What the relay answers about compression, before it opens.
  public func compress(_ answer: String) { agreed.withLock { $0 = MessageCompression(answer: answer) } }

  /// The code the client closed this connection with, if it did.
  public var closedByClient: Int? { closedCode.withLock { $0 } }

  public func deliver(_ event: TransportEvent) async {
    await events(event)
  }

  /// Delivers one text frame.
  public func deliver(text: String) async {
    await events(.message(Array(text.utf8)))
  }
}
