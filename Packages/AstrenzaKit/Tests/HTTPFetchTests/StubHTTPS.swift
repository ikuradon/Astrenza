import Foundation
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
      // URLSession's errors name the URL they failed for.
      let info: [String: Any] = [
        NSURLErrorFailingURLErrorKey: url, NSURLErrorFailingURLStringErrorKey: url.absoluteString,
      ]
      client?.urlProtocol(self, didFailWithError: URLError(code, userInfo: info))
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
