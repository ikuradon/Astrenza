import AstrenzaCore
import Foundation
import Network
import RelayCore
import Synchronization
import Testing

@testable import RelayPool

/// The WebSocket connection's delegate, called directly (no task is resumed, so nothing reaches the network): the
/// upgrade follows no redirect, and the failed upgrade closes the connection once, as any failed attempt does, so the
/// connection machine backs off (`ConnectionTests`: a `closed` without a code while connecting schedules a backoff).
@Suite(.hangCap)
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

  /// A relay that answers the upgrade with something else says why, and for how long: a server on this machine.
  @Test(arguments: [
    ("429 Too Many Requests\r\nRetry-After: 40", ConnectionEnd(status: 429, retryAfter: .seconds(40))),
    ("503 Service Unavailable", ConnectionEnd(status: 503)),
  ])
  func aRefusedUpgradeSaysWhy(answer: String, end: ConnectionEnd) async throws {
    let listener = try NWListener(using: .tcp, on: .any)
    listener.newConnectionHandler = { connection in
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { _, _, _, _ in
        let head = Data("HTTP/1.1 \(answer)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: head, isComplete: true, completion: .contentProcessed { _ in })
      }
    }
    defer { listener.cancel() }
    let (ports, ready) = AsyncStream<NWEndpoint.Port>.makeStream()
    listener.stateUpdateHandler = { if case .ready = $0, let port = listener.port { ready.yield(port) } }
    listener.start(queue: .global())
    let port = try #require(await ports.first { _ in true })
    let url = try #require(URL(string: "ws://" + "127.0.0.1:\(port)"))
    let (received, continuation) = AsyncStream<TransportEvent>.makeStream()
    let request = WebSocketRequest(url: url, userAgent: "Astrenza/0.1", maximumMessageSize: 1024)
    let connection = URLSessionTransport().connect(request) { continuation.yield($0) }
    defer { connection.close(code: 1000) }
    #expect(await received.first { _ in true } == .closed(end))
  }
}
