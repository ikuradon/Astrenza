import Foundation
import Testing

@testable import HTTPFetch

/// The loader on a stub URL protocol (no network; every host is an example host).
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PublicHTTPSLoaderTests {
  static func loader() -> PublicHTTPSLoader {
    PublicHTTPSLoader(userAgent: "Astrenza/0.1", timeout: 20, protocolClasses: [StubHTTPS.self])
  }

  static func url(_ text: String) throws -> URL {
    try #require(URL(string: text))
  }

  static let png: StubHTTPS.Answer = .body(
    status: 200, headers: ["Content-Type": "image/PNG; charset=binary"], Data([0x89, 0x50, 0x4E, 0x47]))

  @Test func aLoadReturnsTheBodyAndItsMediaType() async throws {
    StubHTTPS.reset(["img.example.com": Self.png])
    let resource = try await Self.loader().load(
      try Self.url("https://img.example.com/a.png"), accept: "image/*", maximumSize: 1024)
    #expect(resource.body == Data([0x89, 0x50, 0x4E, 0x47]))
    #expect(resource.mediaType == "image/png")
    let request = try #require(StubHTTPS.requests.first)
    #expect(request.value(forHTTPHeaderField: "Accept") == "image/*")
    #expect(request.value(forHTTPHeaderField: "User-Agent") == "Astrenza/0.1")
  }

  @Test func onlyHTTPSWithoutUserInformationIsAsked() async throws {
    StubHTTPS.reset(["img.example.com": Self.png])
    let loader = Self.loader()
    for text in ["http://img.example.com/a.png", "ftp://img.example.com/a.png", "https://user:pw@img.example.com/a"] {
      await #expect(throws: HTTPSLoadError.notHTTPS, "\(text)") {
        _ = try await loader.load(try Self.url(text), accept: "*/*", maximumSize: 1024)
      }
    }
    #expect(StubHTTPS.requests.isEmpty)
  }

  @Test func aHostThatIsNotPublicIsNeverAsked() async throws {
    StubHTTPS.reset()
    let loader = Self.loader()
    for text in [
      "https://printer.local/a.png", "https://localhost/a.png", "https://127.0.0.1/a.png", "https://[::1]/a.png",
      "https://router.lan/a.png", "https://intranet/a.png", "https://10.0.0.1/a.png", "https://0x7f.1/a.png",
      "https://db.internal/a.png", "https://img%2Eexample.com/a.png",
    ] {
      await #expect(throws: HTTPSLoadError.notAPublicHost, "\(text)") {
        _ = try await loader.load(try Self.url(text), accept: "*/*", maximumSize: 1024)
      }
    }
    #expect(StubHTTPS.requests.isEmpty)
  }

  /// The delegate refuses the redirect: the target is never asked, and the redirect response fails the load.
  @Test func aRedirectIsRefusedByTheDelegateAndNeverFollowed() async throws {
    StubHTTPS.reset([
      "moved.example.com": .redirect(to: "https://img.example.com/a.png"), "img.example.com": Self.png,
    ])
    let loader = Self.loader()
    await #expect(throws: HTTPSLoadError.redirectRefused) {
      _ = try await loader.load(try Self.url("https://moved.example.com/a.png"), accept: "*/*", maximumSize: 1024)
    }
    #expect(loader.refusal.refused == 1, "the session delegate saw the redirect and refused it")
    #expect(StubHTTPS.requests.map { $0.url?.host } == ["moved.example.com"], "the target was never asked")
  }

  @Test func theDelegateAnswersEveryRedirectWithNoRequest() async throws {
    let refusal = RedirectRefusal()
    let from = try Self.url("https://a.example.com")
    let target = try Self.url("https://b.example.com")
    let task = URLSession.shared.dataTask(with: URLRequest(url: from))
    let response = try #require(
      HTTPURLResponse(url: from, statusCode: 301, httpVersion: nil, headerFields: ["Location": target.absoluteString]))
    let next = await refusal.urlSession(
      URLSession.shared, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: target))
    #expect(next == nil && refusal.refused == 1)
  }

  @Test func aBodyOverTheCapIsRefusedWhileItStreams() async throws {
    StubHTTPS.reset([
      "endless.example.com": .endless,
      "large.example.com": .body(status: 200, headers: [:], Data(repeating: 1, count: 2048)),
      "exact.example.com": .body(status: 200, headers: [:], Data(repeating: 1, count: 1024)),
    ])
    let loader = Self.loader()
    for host in ["endless", "large"] {
      await #expect(throws: HTTPSLoadError.tooLarge, "\(host)") {
        _ = try await loader.load(try Self.url("https://\(host).example.com/a"), accept: "*/*", maximumSize: 1024)
      }
    }
    let exact = try await loader.load(try Self.url("https://exact.example.com/a"), accept: "*/*", maximumSize: 1024)
    #expect(exact.body.count == 1024)
  }

  @Test func aDeclaredLengthOverTheCapIsRefused() async throws {
    StubHTTPS.reset([
      "declared.example.com": .body(status: 200, headers: ["Content-Length": "\(1024 * 1024)"], Data(count: 16))
    ])
    await #expect(throws: HTTPSLoadError.tooLarge) {
      _ = try await Self.loader().load(
        try Self.url("https://declared.example.com/a"), accept: "*/*", maximumSize: 1024)
    }
  }

  /// A transport failure is `.network` or `.timedOut`, with no text: a `URLError` names the URL. No error's
  /// description names the URL or its host.
  @Test func failuresCarryNoTextThatNamesTheURL() async throws {
    StubHTTPS.reset([
      "offline.example.com": .failure(.notConnectedToInternet), "slow.example.com": .failure(.timedOut),
      "tls.example.com": .failure(.serverCertificateUntrusted),
      "missing.example.com": .body(status: 404, headers: [:], Data()),
      "moved.example.com": .redirect(to: "https://img.example.com/a.png"),
    ])
    let loader = Self.loader()
    let expected: [String: HTTPSLoadError] = [
      "offline": .network, "slow": .timedOut, "tls": .network, "missing": .status(404), "moved": .redirectRefused,
    ]
    for host in expected.keys.sorted() {
      let url = try Self.url("https://\(host).example.com/secret-path")
      do {
        _ = try await loader.load(url, accept: "*/*", maximumSize: 1024)
        Issue.record("\(host) loaded")
      } catch {
        #expect(error == expected[host], "\(host)")
        for description in ["\(error)", String(reflecting: error), error.localizedDescription] {
          #expect(!description.contains("example.com") && !description.contains("secret-path"), "\(description)")
        }
      }
    }
  }

  @Test func theSessionKeepsNothingAndSharesNothing() {
    let configuration = PublicHTTPSLoader(userAgent: "Astrenza/0.1").sessionConfiguration
    #expect(configuration.timeoutIntervalForRequest == 10 && configuration.timeoutIntervalForResource == 10)
    #expect(configuration.httpCookieAcceptPolicy == .never && !configuration.httpShouldSetCookies)
    #expect(configuration.httpCookieStorage == nil && configuration.urlCredentialStorage == nil)
    #expect(configuration.urlCache == nil && configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
  }
}
