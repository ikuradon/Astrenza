import Foundation
import RelayCore
import Synchronization

/// WebSockets on `URLSessionWebSocketTask` (decision 0002, "Transport"): one ephemeral session per connection (no
/// cookies or cache shared between accounts or relays), the app's `User-Agent` on the upgrade, a raised maximum message
/// size, every redirect of the upgrade refused, and every event funnelled through one serial stream so the receiver sees
/// them in wire order.
public struct URLSessionTransport: WebSocketTransport {
  public init() {}

  public func connect(
    _ request: WebSocketRequest, events: @escaping @Sendable (TransportEvent) async -> Void
  ) -> any WebSocketConnection {
    let connection = URLSessionWebSocketConnection(request: request, events: events)
    connection.start()
    return connection
  }
}

final class URLSessionWebSocketConnection: NSObject, URLSessionWebSocketDelegate, WebSocketConnection, Sendable {
  private struct State {
    var session: URLSession?
    var task: URLSessionWebSocketTask?
    var finished = false
    var compression: MessageCompression?
  }

  private let request: WebSocketRequest
  private let state = Mutex(State())
  private let stream: AsyncStream<TransportEvent>
  private let continuation: AsyncStream<TransportEvent>.Continuation
  private let events: @Sendable (TransportEvent) async -> Void

  init(request: WebSocketRequest, events: @escaping @Sendable (TransportEvent) async -> Void) {
    self.request = request
    self.events = events
    (stream, continuation) = AsyncStream.makeStream(of: TransportEvent.self, bufferingPolicy: .unbounded)
    super.init()
  }

  func start() {
    deliverEvents()
    var urlRequest = URLRequest(url: request.url)
    urlRequest.setValue(request.userAgent, forHTTPHeaderField: "User-Agent")
    let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    let task = session.webSocketTask(with: urlRequest)
    task.maximumMessageSize = request.maximumMessageSize
    state.withLock {
      $0.session = session
      $0.task = task
    }
    task.resume()
    receiveNext(task)
  }

  /// Starts the one consumer: each event is awaited before the next, so the receiver sees the wire order.
  func deliverEvents() {
    let stream = stream
    let events = events
    Task {
      for await event in stream { await events(event) }
    }
  }

  private func receiveNext(_ task: URLSessionWebSocketTask) {
    task.receive { [weak self] result in
      guard let self else { return }
      switch result {
      case .success(.string(let text)):
        self.emit(.message(Array(text.utf8)))
        self.receiveNext(task)
      case .success(.data(let data)):
        self.emit(.message([UInt8](data)))
        self.receiveNext(task)
      case .success:
        self.receiveNext(task)
      case .failure:
        self.finish(Self.end(of: task))
      }
    }
  }

  /// A refused upgrade fails the task, which keeps the answer: its status says whether the relay is gone or wants fewer
  /// connections. After an upgrade that succeeded the answer is the 101, which says nothing.
  private static func end(of task: URLSessionTask) -> ConnectionEnd {
    let code = (task as? URLSessionWebSocketTask).flatMap { Self.code($0.closeCode) }
    guard code == nil, let answer = task.response as? HTTPURLResponse, answer.statusCode != 101 else {
      return ConnectionEnd(code: code)
    }
    let retryAfter = answer.value(forHTTPHeaderField: "Retry-After")
    return ConnectionEnd(
      status: answer.statusCode,
      retryAfter: retryAfter.flatMap {
        ConnectionEnd.retryAfter($0, unixTime: Int64(Date().timeIntervalSince1970))
      })
  }

  private static func code(_ closeCode: URLSessionWebSocketTask.CloseCode) -> Int? {
    closeCode == .invalid ? nil : closeCode.rawValue
  }

  private func emit(_ event: TransportEvent) {
    let open = state.withLock { !$0.finished }
    if open { continuation.yield(event) }
  }

  /// Reports `.closed` once, stops the stream and invalidates the session.
  private func finish(_ end: ConnectionEnd) {
    let first = state.withLock { state -> Bool in
      guard !state.finished else { return false }
      state.finished = true
      state.task?.cancel(with: .normalClosure, reason: nil)
      state.session?.invalidateAndCancel()
      return true
    }
    guard first else { return }
    continuation.yield(.closed(end))
    continuation.finish()
  }

  // MARK: - WebSocketConnection

  var compression: MessageCompression? { state.withLock { $0.compression } }

  func send(_ text: String) {
    state.withLock { state in
      guard !state.finished else { return }
      guard let task = state.task else { return }
      task.send(.string(text)) { [weak self] error in
        if error != nil { self?.finish(Self.end(of: task)) }
      }
    }
  }

  func sendPing() {
    state.withLock { state in
      guard !state.finished else { return }
      state.task?.sendPing { [weak self] error in
        // A failed ping needs no event: the connection machine's ping timeout finds the dead socket.
        if error == nil { self?.emit(.pong) }
      }
    }
  }

  func close(code: Int) {
    let first = state.withLock { state -> Bool in
      guard !state.finished else { return false }
      state.finished = true
      let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
      state.task?.cancel(with: closeCode, reason: nil)
      state.session?.finishTasksAndInvalidate()
      return true
    }
    guard first else { return }
    continuation.yield(.closed(code: code))
    continuation.finish()
  }

  // MARK: - URLSessionWebSocketDelegate

  /// Refuses every redirect of the upgrade: the task then fails, which closes the connection like any failed attempt
  /// (and the connection machine backs off). A relay list names the relay, and a redirect could send the upgrade and
  /// the REQs after it to any address, an IP literal on the local network included, which the name check never sees.
  /// The cost is that a relay that redirects its upgrade does not connect.
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    nil
  }

  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
  ) {
    let answer = webSocketTask.response as? HTTPURLResponse
    let compression = MessageCompression(answer: answer?.value(forHTTPHeaderField: "Sec-WebSocket-Extensions"))
    state.withLock { $0.compression = compression }
    emit(.opened)
  }

  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
  ) {
    finish(ConnectionEnd(code: Self.code(closeCode)))
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    finish(Self.end(of: task))
  }
}
