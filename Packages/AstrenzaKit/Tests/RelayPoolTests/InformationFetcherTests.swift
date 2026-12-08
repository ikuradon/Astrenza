import Foundation
import NostrKit
import RelayCore
import Synchronization
import Testing

@testable import RelayPool

/// The NIP-11 fetcher on a stub URL protocol (no network): the size cap holds while the body streams (the M2b-3
/// review's m2).
@Suite(.timeLimit(.minutes(1)))
struct InformationFetcherTests {
  static func fetcher() -> URLSessionInformationFetcher {
    URLSessionInformationFetcher(userAgent: "Astrenza/0.1", timeout: 20, protocolClasses: [StubBody.self])
  }

  @Test func aSmallDocumentIsRead() async throws {
    let document = try await Self.fetcher().fetch(RelayURL("wss://small.example.com"))
    #expect(document.maxLimit == 5)
  }

  /// An endless body without a length is cut at the cap; the old buffered read ran until the timeout.
  @Test func anEndlessBodyStopsAtTheCap() async {
    let start = ContinuousClock.now
    await #expect(throws: URLSessionInformationFetcher.FetchError.tooLarge) {
      _ = try await Self.fetcher().fetch(RelayURL("wss://endless.example.com"))
    }
    #expect(ContinuousClock.now - start < .seconds(10), "stopped at the cap, not at the timeout")
  }

  @Test func aDeclaredLengthOverTheCapIsRefusedAtOnce() async {
    await #expect(throws: URLSessionInformationFetcher.FetchError.tooLarge) {
      _ = try await Self.fetcher().fetch(RelayURL("wss://declared.example.com"))
    }
  }
}

/// Serves `small.example.com` a short document, `declared.example.com` a header declaring 1 MiB, and
/// `endless.example.com` 16 KiB chunks without a length until the client stops.
final class StubBody: URLProtocol, @unchecked Sendable {
  private let stopped = Mutex(false)

  override static func canInit(with request: URLRequest) -> Bool {
    request.url?.host?.hasSuffix(".example.com") == true
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host else { return }
    switch host {
    case "small.example.com":
      respond(url, headers: ["Content-Type": "application/nostr+json"])
      client?.urlProtocol(self, didLoad: Data(#"{"limitation":{"max_limit":5}}"#.utf8))
      client?.urlProtocolDidFinishLoading(self)
    case "declared.example.com":
      respond(url, headers: ["Content-Length": "\(1024 * 1024)"])
      client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: 1024))
    default:
      respond(url, headers: [:])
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

  private func respond(_ url: URL, headers: [String: String]) {
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
    if let response { client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
  }
}
