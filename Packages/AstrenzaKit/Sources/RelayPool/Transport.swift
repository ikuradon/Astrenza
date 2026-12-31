import Foundation
import RelayCore

/// What a WebSocket connection reports, in wire order.
public enum TransportEvent: Hashable, Sendable {
  /// The HTTP upgrade succeeded.
  case opened
  /// One text or binary frame, as bytes.
  case message([UInt8])
  /// The answer to `sendPing()`.
  case pong
  /// The connection closed or failed to open, in the peer's words when it had some. Always the last event of a
  /// connection, at most once.
  case closed(ConnectionEnd)

  public static func closed(code: Int?) -> TransportEvent { .closed(ConnectionEnd(code: code)) }
}

/// How to open one WebSocket.
public struct WebSocketRequest: Hashable, Sendable {
  public var url: URL
  /// Sent with the HTTP upgrade. It names the app and its version, never anything about the account (decision 0002).
  public var userAgent: String
  /// The largest message the connection accepts, in bytes (`URLSessionWebSocketTask` defaults to 1 MiB, less than
  /// some kind 3 events).
  public var maximumMessageSize: Int

  public init(url: URL, userAgent: String, maximumMessageSize: Int) {
    self.url = url
    self.userAgent = userAgent
    self.maximumMessageSize = maximumMessageSize
  }
}

/// One open (or opening) WebSocket. Sends are queued in call order; failures surface as `.closed`.
public protocol WebSocketConnection: Sendable {
  func send(_ text: String)
  func sendPing()
  /// How its messages are compressed, once it opened; nil when they are not.
  var compression: MessageCompression? { get }
  /// Closes with this code. Events after this are not needed (the pool drops them by socket generation).
  func close(code: Int)
}

extension WebSocketConnection {
  public var compression: MessageCompression? { nil }
}

/// Opens WebSockets. `events` receives the connection's events one at a time, each awaited before the next, so the
/// receiver sees the wire order (decision 0002: EOSE never overtakes the EVENTs before it).
public protocol WebSocketTransport: Sendable {
  func connect(
    _ request: WebSocketRequest, events: @escaping @Sendable (TransportEvent) async -> Void
  ) -> any WebSocketConnection
}
