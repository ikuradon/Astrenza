import Foundation
import SyncCore
import Synchronization

/// Serves the test hosts (`*.example.com`) and records every request it was asked for. No network.
final class StubHTTPS: URLProtocol, @unchecked Sendable {
  /// A response by host name.
  enum Answer {
    case body(status: Int, headers: [String: String], Data)
    case redirect(to: String)
    case failure(URLError.Code)
    /// 200 and a body that never ends.
    case endless
    /// No answer at all.
    case silent
  }

  private static let asked = Mutex<[URLRequest]>([])
  private static let answers = Mutex<[String: Answer]>([:])
  private let stopped = Mutex(false)

  static var requests: [URLRequest] { asked.withLock { $0 } }

  static func reset(_ answers: [String: Answer] = [:]) {
    asked.withLock { $0 = [] }
    Self.answers.withLock { $0 = answers }
  }

  override static func canInit(with request: URLRequest) -> Bool {
    request.url?.host?.hasSuffix(".example.com") == true
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host else { return }
    Self.asked.withLock { $0.append(request) }
    let answer = Self.answers.withLock { $0[host] } ?? .body(status: 404, headers: [:], Data())
    switch answer {
    case .body(let status, let headers, let data):
      respond(url, status: status, headers: headers)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    case .redirect(let target):
      guard let targetURL = URL(string: target),
        let response = HTTPURLResponse(
          url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])
      else { return }
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: targetURL), redirectResponse: response)
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
    case .failure(let code):
      // URLSession's errors name the URL they failed for, in both keys. The string key by its value: its constant is
      // deprecated, and URLSession still sets the key.
      let info: [String: Any] = [
        NSURLErrorFailingURLErrorKey: url, "NSErrorFailingURLStringKey": url.absoluteString,
      ]
      client?.urlProtocol(self, didFailWithError: URLError(code, userInfo: info))
    case .silent:
      break
    case .endless:
      respond(url, status: 200, headers: [:])
      DispatchQueue.global().async { [self] in
        let chunk = Data(repeating: 0x20, count: 16 * 1024)
        while !stopped.withLock({ $0 }) {
          client?.urlProtocol(self, didLoad: chunk)
          usleep(1000)
        }
      }
    }
  }

  override func stopLoading() {
    stopped.withLock { $0 = true }
  }

  private func respond(_ url: URL, status: Int, headers: [String: String]) {
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
    if let response { client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
  }
}

/// Answers every `*.example.com` name with a public address from the documentation range, except the names given.
struct StubResolver: HostResolving {
  struct NotFound: Error {}

  var overrides: [String: [HostAddress]] = [:]

  func addresses(of host: String) async throws -> [HostAddress] {
    if let addresses = overrides[host] { return addresses }
    guard host.hasSuffix(".example.com") else { throw NotFound() }
    return [.v4([203, 0, 113, 10]), .v6([0x20, 0x01, 0x0D, 0xB8] + [UInt8](repeating: 0, count: 11) + [1])]
  }
}

/// A resolver that never answers.
struct SilentResolver: HostResolving {
  func addresses(of host: String) async throws -> [HostAddress] {
    try await Task.sleep(for: .seconds(3600))
    return []
  }
}

/// A resolver that never answers and says each time it is asked.
struct AskedResolver: HostResolving {
  let asked: AsyncStream<Void>.Continuation

  func addresses(of host: String) async throws -> [HostAddress] {
    asked.yield()
    try await Task.sleep(for: .seconds(3600))
    return []
  }
}

/// Counts calls from any task.
final class Calls: Sendable {
  private let calls = Mutex(0)

  var total: Int { calls.withLock { $0 } }

  func count() {
    calls.withLock { $0 += 1 }
  }
}

/// The value of `task`, or nil when it has not finished within `seconds`: a hang fails the test at this generous cap
/// instead of stopping the run (the task is not awaited past it).
func value<T: Sendable>(of task: Task<T, Never>, within seconds: Double) async -> T? {
  let (values, continuation) = AsyncStream<T?>.makeStream()
  Task { continuation.yield(await task.value) }
  Task {
    try? await Task.sleep(for: .seconds(seconds))
    continuation.yield(nil)
  }
  for await value in values { return value }
  return nil
}
