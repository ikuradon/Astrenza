import Foundation
import HTTPFetch
import NostrKit
import NostrTestSupport
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// The NIP-05 resolver on a stub URL protocol (no network; hosts are examples, keys throwaway, R12).
@Suite(.serialized, .timeLimit(.minutes(1)))
struct NIP05ResolverTests {
  static let alice = TestSigner(label: "nip05-alice").publicKey
  static let other = TestSigner(label: "nip05-other").publicKey

  static func resolver() -> URLSessionNIP05Resolver {
    URLSessionNIP05Resolver(
      userAgent: "Astrenza/0.1", timeout: 20, protocolClasses: [StubNIP05.self], resolver: NIP05ExampleResolver())
  }

  static func address(_ text: String) throws -> NIP05Address {
    try #require(NIP05Address(text))
  }

  @Test func aDocumentResolvesToTheKeyAndItsRelays() async throws {
    StubNIP05.reset()
    let resolution = try await Self.resolver().resolve(try Self.address("Alice@ok.example.com"))
    #expect(resolution.publicKey == Self.alice)
    #expect(resolution.relays == ["wss://relay.example.com"])
    let request = try #require(StubNIP05.requests.first)
    #expect(request.url?.absoluteString == "https://ok.example.com/.well-known/nostr.json?name=alice")
    #expect(request.value(forHTTPHeaderField: "User-Agent") == "Astrenza/0.1")
  }

  @Test func verifyChecksTheNameAgainstTheKey() async throws {
    StubNIP05.reset()
    let resolver = Self.resolver()
    let address = try Self.address("alice@ok.example.com")
    #expect(try await resolver.verify(address, names: Self.alice) == ["wss://relay.example.com"])
    await #expect(throws: NIP05LookupError.otherKey) { try await resolver.verify(address, names: Self.other) }
  }

  /// The delegate refuses the redirect: the target is never asked, and the redirect response fails the lookup.
  @Test func aRedirectIsRefusedByTheDelegateAndNeverFollowed() async throws {
    StubNIP05.reset()
    let resolver = Self.resolver()
    await #expect(throws: NIP05LookupError.redirectRefused) {
      _ = try await resolver.resolve(try Self.address("alice@redirect.example.com"))
    }
    #expect(resolver.refusal.refused == 1, "the session delegate saw the redirect and refused it")
    #expect(StubNIP05.requests.map { $0.url?.host } == ["redirect.example.com"], "the target was never asked")
  }

  @Test func anEndlessBodyStopsAtTheCap() async throws {
    StubNIP05.reset()
    await #expect(throws: NIP05LookupError.tooLarge) {
      _ = try await Self.resolver().resolve(try Self.address("alice@endless.example.com"))
    }
  }

  @Test func aDeclaredLengthOverTheCapIsRefused() async throws {
    StubNIP05.reset()
    await #expect(throws: NIP05LookupError.tooLarge) {
      _ = try await Self.resolver().resolve(try Self.address("alice@declared.example.com"))
    }
  }

  @Test func otherFailures() async throws {
    StubNIP05.reset()
    let resolver = Self.resolver()
    await #expect(throws: NIP05LookupError.status(404)) {
      _ = try await resolver.resolve(try Self.address("alice@missing.example.com"))
    }
    await #expect(throws: NIP05LookupError.nameNotFound) {
      _ = try await resolver.resolve(try Self.address("bob@ok.example.com"))
    }
    do {
      _ = try await resolver.resolve(try Self.address("alice@duplicate.example.com"))
      Issue.record("a document with a duplicate key resolved")
    } catch {
      guard case NIP05LookupError.invalidDocument = error else {
        Issue.record("unexpected \(error)")
        return
      }
    }
  }

  /// A transport failure is `.network` or `.timedOut`, with no text: a `URLError` names the document URL, which holds
  /// the address. No lookup error's description names the address or its domain.
  @Test func noLookupErrorNamesTheAddress() async throws {
    StubNIP05.reset()
    let resolver = Self.resolver()
    let expected: [String: NIP05LookupError] = [
      "alice@offline.example.com": .network, "alice@slow.example.com": .timedOut,
      "alice@missing.example.com": .status(404), "bob@ok.example.com": .nameNotFound,
      "alice@redirect.example.com": .redirectRefused, "alice@declared.example.com": .tooLarge,
    ]
    for text in expected.keys.sorted() + ["alice@duplicate.example.com"] {
      let address = try Self.address(text)
      do {
        _ = try await resolver.resolve(address)
        Issue.record("\(text) resolved")
      } catch {
        if let want = expected[text] { #expect(error == want, "\(text)") }
        for description in ["\(error)", String(reflecting: error), error.localizedDescription] {
          #expect(!description.contains(address.domain), "\(description)")
          #expect(!description.contains(text), "\(description)")
        }
      }
    }
  }

  @Test func aLocalHostIsNeverAsked() async throws {
    StubNIP05.reset()
    for text in ["alice@printer.local", "alice@router.lan", "alice@db.internal", "alice@service.onion"] {
      await #expect(throws: NIP05LookupError.notAPublicHost) {
        _ = try await Self.resolver().resolve(try Self.address(text))
      }
    }
    #expect(StubNIP05.requests.isEmpty)
  }

  /// The domain's addresses are checked too: one that is not public refuses the lookup before anything is asked.
  @Test func aDomainThatResolvesToALocalAddressIsNeverAsked() async throws {
    StubNIP05.reset()
    await #expect(throws: NIP05LookupError.notAPublicHost) {
      _ = try await Self.resolver().resolve(try Self.address("alice@rebound.example.com"))
    }
    await #expect(throws: NIP05LookupError.network) {
      _ = try await Self.resolver().resolve(try Self.address("alice@nowhere.example.com"))
    }
    #expect(StubNIP05.requests.isEmpty)
  }

  @Test func theSessionUsesHTTPSTheTimeoutAndNoCookies() throws {
    let address = try Self.address("alice@ok.example.com")
    #expect(URLSessionNIP05Resolver.documentURL(address)?.scheme == "https")
    let configuration = URLSessionNIP05Resolver(userAgent: "Astrenza/0.1").sessionConfiguration
    #expect(configuration.timeoutIntervalForRequest == 10 && configuration.timeoutIntervalForResource == 10)
    #expect(configuration.httpCookieAcceptPolicy == .never && !configuration.httpShouldSetCookies)
  }
}

/// Every `*.example.com` name resolves to a documentation address, except `rebound.example.com` (a public name with
/// a private address) and `nowhere.example.com` (no address).
struct NIP05ExampleResolver: HostResolving {
  struct NotFound: Error {}

  func addresses(of host: String) async throws -> [HostAddress] {
    switch host {
    case "rebound.example.com": return [.v4([203, 0, 113, 10]), .v4([10, 0, 0, 1])]
    case "nowhere.example.com": throw NotFound()
    default: return host.hasSuffix(".example.com") ? [.v4([203, 0, 113, 10])] : []
    }
  }
}

/// Serves the NIP-05 hosts of the tests and records every request it was asked for.
final class StubNIP05: URLProtocol, @unchecked Sendable {
  private static let asked = Mutex<[URLRequest]>([])
  private let stopped = Mutex(false)

  static var requests: [URLRequest] { asked.withLock { $0 } }

  static func reset() {
    asked.withLock { $0 = [] }
  }

  override static func canInit(with request: URLRequest) -> Bool {
    request.url?.host?.hasSuffix(".example.com") == true
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host else { return }
    Self.asked.withLock { $0.append(request) }
    let alice = NIP05ResolverTests.alice.hex
    switch host {
    case "ok.example.com":
      respond(url, status: 200, headers: ["Content-Type": "application/json"])
      let json = #"{"names":{"alice":"\#(alice)"},"relays":{"\#(alice)":["wss://relay.example.com"]}}"#
      client?.urlProtocol(self, didLoad: Data(json.utf8))
      client?.urlProtocolDidFinishLoading(self)
    case "duplicate.example.com":
      respond(url, status: 200, headers: [:])
      client?.urlProtocol(self, didLoad: Data(#"{"names":{"alice":"\#(alice)","alice":"\#(alice)"}}"#.utf8))
      client?.urlProtocolDidFinishLoading(self)
    case "redirect.example.com":
      guard let target = URL(string: "https://ok.example.com/.well-known/nostr.json?name=alice"),
        let response = HTTPURLResponse(
          url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])
      else { return }
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
    case "offline.example.com", "slow.example.com":
      // URLSession's errors name the URL they failed for, in both keys. The string key by its value: its constant is
      // deprecated, and URLSession still sets the key.
      let code: URLError.Code = host == "slow.example.com" ? .timedOut : .notConnectedToInternet
      let info: [String: Any] = [
        NSURLErrorFailingURLErrorKey: url, "NSErrorFailingURLStringKey": url.absoluteString,
      ]
      client?.urlProtocol(self, didFailWithError: URLError(code, userInfo: info))
    case "missing.example.com":
      respond(url, status: 404, headers: [:])
      client?.urlProtocolDidFinishLoading(self)
    case "declared.example.com":
      respond(url, status: 200, headers: ["Content-Length": "\(1024 * 1024)"])
      client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: 1024))
    default:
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
