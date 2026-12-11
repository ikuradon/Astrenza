import Foundation
import HTTPFetch
import NostrKit
import RelayCore
import SyncCore
import Synchronization
import Testing

@testable import RelayPool

/// The NIP-11 fetcher on the public loader, over a stub URL protocol that answers every request (no network) and a
/// stub resolver: the size cap holds while the body streams, and a redirect, a `ws` relay or a name that resolves to a
/// local address is refused before anything else is asked.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct InformationFetcherTests {
  static func fetcher(_ resolver: any HostResolving = PublicResolver()) -> URLSessionInformationFetcher {
    URLSessionInformationFetcher(
      loader: PublicHTTPSLoader(
        userAgent: "Astrenza/0.1", timeout: 20, protocolClasses: [StubInformation.self], resolver: resolver))
  }

  @Test func aSmallDocumentIsReadWithTheNostrMediaType() async throws {
    StubInformation.reset()
    let document = try await Self.fetcher().fetch(RelayURL("wss://small.example.com"))
    #expect(document.maxLimit == 5)
    let request = try #require(StubInformation.requests.first)
    #expect(request.url?.absoluteString == "https://small.example.com")
    #expect(request.value(forHTTPHeaderField: "Accept") == "application/nostr+json")
    #expect(request.value(forHTTPHeaderField: "User-Agent") == "Astrenza/0.1")
  }

  /// An endless body without a length is cut at the cap; a buffered read would run until the timeout, which throws
  /// another error, so `tooLarge` proves the cut.
  @Test func anEndlessBodyStopsAtTheCap() async {
    StubInformation.reset()
    await #expect(throws: HTTPSLoadError.tooLarge) {
      _ = try await Self.fetcher().fetch(RelayURL("wss://endless.example.com"))
    }
  }

  @Test func aDeclaredLengthOverTheCapIsRefusedAtOnce() async {
    StubInformation.reset()
    await #expect(throws: HTTPSLoadError.tooLarge) {
      _ = try await Self.fetcher().fetch(RelayURL("wss://declared.example.com"))
    }
  }

  /// A relay from anyone's relay list answers its document with a redirect into the local network: the redirect is
  /// refused and its target is never asked.
  @Test func aRedirectToTheLocalNetworkIsRefusedAndItsTargetNeverAsked() async {
    StubInformation.reset()
    await #expect(throws: HTTPSLoadError.redirectRefused) {
      _ = try await Self.fetcher().fetch(RelayURL("wss://moved.example.com"))
    }
    #expect(StubInformation.requests.map { $0.url?.absoluteString } == ["https://moved.example.com"])
  }

  @Test func aRelayNameThatResolvesToALocalAddressIsNeverAsked() async {
    StubInformation.reset()
    let resolver = PublicResolver(overrides: ["inside.example.com": [.v4([192, 168, 0, 1])]])
    await #expect(throws: HTTPSLoadError.notAPublicHost) {
      _ = try await Self.fetcher(resolver).fetch(RelayURL("wss://inside.example.com"))
    }
    #expect(StubInformation.requests.isEmpty)
  }

  /// A `ws` relay's document would be plain HTTP: it is not fetched.
  @Test func aPlainRelayHasNoDocumentFetched() async {
    StubInformation.reset()
    await #expect(throws: URLSessionInformationFetcher.FetchError.notARelayURL) {
      _ = try await Self.fetcher().fetch(RelayURL("ws://small.example.com"))
    }
    #expect(URLSessionInformationFetcher.documentURL(RelayURL("ws://small.example.com")) == nil)
    #expect(
      URLSessionInformationFetcher.documentURL(RelayURL("wss://a.example.com:4443/x"))?.absoluteString
        == "https://a.example.com:4443/x")
    #expect(StubInformation.requests.isEmpty)
  }
}

/// Answers every `*.example.com` name with a public address from the documentation range, except the names given.
struct PublicResolver: HostResolving {
  struct NotFound: Error {}

  var overrides: [String: [HostAddress]] = [:]

  func addresses(of host: String) async throws -> [HostAddress] {
    if let addresses = overrides[host] { return addresses }
    guard host.hasSuffix(".example.com") else { throw NotFound() }
    return [.v4([203, 0, 113, 10])]
  }
}

/// Answers every request, so nothing reaches the network, and records each: `small.example.com` a short document,
/// `declared.example.com` a header declaring 1 MiB, `moved.example.com` a redirect to a local address,
/// `endless.example.com` 16 KiB chunks without a length until the client stops, anything else 404.
final class StubInformation: URLProtocol, @unchecked Sendable {
  private static let asked = Mutex<[URLRequest]>([])
  private let stopped = Mutex(false)

  static var requests: [URLRequest] { asked.withLock { $0 } }

  static func reset() {
    asked.withLock { $0 = [] }
  }

  override static func canInit(with request: URLRequest) -> Bool { true }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else { return }
    Self.asked.withLock { $0.append(request) }
    switch url.host {
    case "small.example.com":
      respond(url, status: 200, headers: ["Content-Type": "application/nostr+json"])
      client?.urlProtocol(self, didLoad: Data(#"{"limitation":{"max_limit":5}}"#.utf8))
      client?.urlProtocolDidFinishLoading(self)
    case "declared.example.com":
      respond(url, status: 200, headers: ["Content-Length": "\(1024 * 1024)"])
      client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: 1024))
    case "moved.example.com":
      let target = "https://192.168.0.1/admin"
      guard let targetURL = URL(string: target),
        let response = HTTPURLResponse(
          url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])
      else { return }
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: targetURL), redirectResponse: response)
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
    case "endless.example.com":
      respond(url, status: 200, headers: [:])
      DispatchQueue.global().async { [self] in
        let chunk = Data(repeating: 0x20, count: 16 * 1024)
        while !stopped.withLock({ $0 }) {
          client?.urlProtocol(self, didLoad: chunk)
          usleep(1000)
        }
      }
    default:
      respond(url, status: 404, headers: [:])
      client?.urlProtocolDidFinishLoading(self)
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
