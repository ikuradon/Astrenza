import Foundation
import Synchronization
import Testing

@testable import RelayPool

/// The WebSocket connection's delegate, called directly (no task is resumed, so nothing reaches the network): the
/// upgrade follows no redirect, and the failed upgrade closes the connection once, as any failed attempt does, so the
/// connection machine backs off (`ConnectionTests`: a `closed` without a code while connecting schedules a backoff).
@Suite(.timeLimit(.minutes(1)))
struct URLSessionTransportTests {
  static func connection(_ events: @escaping @Sendable (TransportEvent) async -> Void = { _ in }) throws
    -> URLSessionWebSocketConnection
  {
    let url = try #require(URL(string: "wss://relay.example.com"))
    return URLSessionWebSocketConnection(
      request: WebSocketRequest(url: url, userAgent: "Astrenza/0.1", maximumMessageSize: 1024), events: events)
  }

  /// A relay that answers the upgrade with a redirect into the local network is not followed there.
  @Test func theUpgradeFollowsNoRedirect() async throws {
    let from = try #require(URL(string: "https://relay.example.com"))
    let target = try #require(URL(string: "http://192.168.0.1/relay"))
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let task = session.webSocketTask(with: try #require(URL(string: "wss://relay.example.com")))
    let response = try #require(
      HTTPURLResponse(url: from, statusCode: 302, httpVersion: nil, headerFields: ["Location": target.absoluteString]))
    let next = try await Self.connection().urlSession(
      session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: target))
    #expect(next == nil)
  }

  /// The refused redirect fails the task: the connection reports `closed` without a code, the event of any failed
  /// attempt (a code would be the relay's, and 4000 would stop reconnecting).
  @Test func aFailedUpgradeClosesWithoutACode() async throws {
    let (received, continuation) = AsyncStream<TransportEvent>.makeStream()
    let connection = try Self.connection { continuation.yield($0) }
    connection.deliverEvents()
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let task = session.webSocketTask(with: try #require(URL(string: "wss://relay.example.com")))
    connection.urlSession(session, task: task, didCompleteWithError: URLError(.badServerResponse))
    var iterator = received.makeAsyncIterator()
    #expect(await iterator.next() == .closed(code: nil))
  }
}
