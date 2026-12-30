import Foundation
import SyncCore
import Testing

@testable import HTTPFetch

/// The loader on a stub URL protocol (no network; every host is an example host).
@Suite(.serialized, .hangCap)
struct PublicHTTPSLoaderTests {
  static func loader(_ resolver: any HostResolving = StubResolver()) -> PublicHTTPSLoader {
    PublicHTTPSLoader(userAgent: "Astrenza/0.1", timeout: 20, protocolClasses: [StubHTTPS.self], resolver: resolver)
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
    #expect(resource.mediaType == "image/png" && resource.charset == "binary")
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

  /// A public name that resolves to a local address, in any spelling, is refused before anything is asked.
  @Test func aNameThatResolvesToALocalAddressIsNeverAsked() async throws {
    let local: [String: [HostAddress]] = [
      "loopback.example.com": [.v4([127, 0, 0, 1])],
      "mixed.example.com": [.v4([203, 0, 113, 10]), .v4([192, 168, 1, 20])],
      "mapped.example.com": [.v6([UInt8](repeating: 0, count: 10) + [0xFF, 0xFF, 10, 0, 0, 1])],
      "metadata.example.com": [.v4([169, 254, 169, 254])],
      "carrier.example.com": [.v4([100, 64, 0, 1])],
      "ula.example.com": [.v6([0xFD] + [UInt8](repeating: 0, count: 14) + [1])],
    ]
    StubHTTPS.reset(Dictionary(uniqueKeysWithValues: local.keys.map { ($0, Self.png) }))
    let loader = Self.loader(StubResolver(overrides: local))
    for host in local.keys.sorted() {
      await #expect(throws: HTTPSLoadError.notAPublicHost, "\(host)") {
        _ = try await loader.load(try Self.url("https://\(host)/a.png"), accept: "*/*", maximumSize: 1024)
      }
    }
    #expect(StubHTTPS.requests.isEmpty)
  }

  /// A name that does not resolve fails as a network failure, and one whose resolver does not answer before the
  /// deadline as a timeout, both unasked.
  @Test func aNameThatDoesNotResolveIsNeverAsked() async throws {
    StubHTTPS.reset(["img.example.com": Self.png, "empty.example.com": Self.png])
    let empty = Self.loader(StubResolver(overrides: ["empty.example.com": []]))
    await #expect(throws: HTTPSLoadError.network) {
      _ = try await empty.load(try Self.url("https://empty.example.com/a.png"), accept: "*/*", maximumSize: 1024)
    }
    let silent = PublicHTTPSLoader(
      userAgent: "Astrenza/0.1", timeout: 20, protocolClasses: [StubHTTPS.self], resolver: SilentResolver(),
      deadline: {})
    #expect(
      await value(of: Self.loading(try Self.url("https://img.example.com/a.png"), with: silent), within: 20)
        == .timedOut)
    #expect(StubHTTPS.requests.isEmpty)
  }

  /// A load in its own task, and the error it ends with (nil when it loaded).
  static func loading(_ url: URL, with loader: PublicHTTPSLoader) -> Task<HTTPSLoadError?, Never> {
    Task {
      do throws(HTTPSLoadError) {
        _ = try await loader.load(url, accept: "*/*", maximumSize: 1024)
        return nil
      } catch {
        return error
      }
    }
  }

  /// A load cancelled while its name resolves (a view that went away) ends at once as a network failure: it does not
  /// wait for the resolver or the deadline, neither of which ever comes here.
  @Test func cancellingALoadWhileItsNameResolvesEndsItAtOnce() async throws {
    StubHTTPS.reset(["img.example.com": Self.png])
    let (asked, resolverAsked) = AsyncStream<Void>.makeStream()
    let loader = PublicHTTPSLoader(
      userAgent: "Astrenza/0.1", timeout: 3600, protocolClasses: [StubHTTPS.self],
      resolver: AskedResolver(asked: resolverAsked), deadline: { try? await Task.sleep(for: .seconds(3600)) })
    let load = Self.loading(try Self.url("https://img.example.com/a.png"), with: loader)
    var iterator = asked.makeAsyncIterator()
    await iterator.next()
    load.cancel()
    #expect(await value(of: load, within: 20) == .network)
    #expect(StubHTTPS.requests.isEmpty)
  }

  /// The host check and the request share one deadline: a request that gets no answer times out when the deadline the
  /// load started with runs out, not after a second one of its own (the session's timeouts are far longer here).
  @Test func theHostCheckAndTheRequestShareOneDeadline() async throws {
    StubHTTPS.reset(["quiet.example.com": .silent])
    let deadlines = Calls()
    let loader = PublicHTTPSLoader(
      userAgent: "Astrenza/0.1", timeout: 3600, protocolClasses: [StubHTTPS.self], resolver: StubResolver(),
      deadline: {
        deadlines.count()
        while StubHTTPS.requests.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
      })
    let load = Self.loading(try Self.url("https://quiet.example.com/a"), with: loader)
    #expect(await value(of: load, within: 20) == .timedOut)
    #expect(deadlines.total == 1)
    #expect(StubHTTPS.requests.map { $0.url?.host } == ["quiet.example.com"])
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

  /// A picture behind a redirect loads (the usual media hosts send to their CDN), and each target is checked like the
  /// first URL: one on the local network, by its name or by the address it resolves to, one without HTTPS and one
  /// redirect too many are never asked.
  @Test func aLoadThatFollowsRedirectsChecksEveryTarget() async throws {
    StubHTTPS.reset([
      "moved.example.com": .redirect(to: "https://twice.example.com/b"),
      "twice.example.com": .redirect(to: "https://img.example.com/a.png"), "img.example.com": Self.png,
      "local.example.com": .redirect(to: "https://192.168.1.1/admin"),
      "rebound.example.com": .redirect(to: "https://loopback.example.com/admin"), "loopback.example.com": Self.png,
      "plain.example.com": .redirect(to: "http://img.example.com/a.png"),
      "loop.example.com": .redirect(to: "https://loop.example.com/a"),
    ])
    let loader = Self.loader(StubResolver(overrides: ["loopback.example.com": [.v4([127, 0, 0, 1])]]))
    let picture = try await loader.load(
      try Self.url("https://moved.example.com/a"), accept: "image/*", maximumSize: 1024, redirects: 2)
    #expect(picture.mediaType == "image/png" && picture.url?.host() == "img.example.com")
    let refused: [(String, HTTPSLoadError)] = [
      ("local", .notAPublicHost), ("rebound", .notAPublicHost), ("plain", .notHTTPS), ("loop", .redirectRefused),
    ]
    for (host, expected) in refused {
      await #expect(throws: expected, "\(host)") {
        _ = try await loader.load(
          try Self.url("https://\(host).example.com/a"), accept: "image/*", maximumSize: 1024, redirects: 2)
      }
    }
    #expect(
      StubHTTPS.requests.compactMap { $0.url?.host } == [
        "moved.example.com", "twice.example.com", "img.example.com", "local.example.com", "rebound.example.com",
        "plain.example.com", "loop.example.com", "loop.example.com", "loop.example.com",
      ])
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

  /// A link preview reads only the head of a page: a prefix load stops at the cap instead of failing, even on a body
  /// that never ends or a declared length over the cap.
  @Test func aPrefixLoadStopsAtTheCap() async throws {
    StubHTTPS.reset([
      "endless.example.com": .endless,
      "declared.example.com": .body(
        status: 200, headers: ["Content-Length": "\(1024 * 1024)"], Data(repeating: 1, count: 4096)),
      "short.example.com": .body(status: 200, headers: [:], Data(repeating: 1, count: 100)),
    ])
    let loader = Self.loader()
    for host in ["endless", "declared"] {
      let page = try await loader.loadPrefix(
        try Self.url("https://\(host).example.com/a"), accept: "text/html", maximumSize: 1024)
      #expect(page.body.count == 1024, "\(host)")
    }
    let short = try await loader.loadPrefix(
      try Self.url("https://short.example.com/a"), accept: "text/html", maximumSize: 1024)
    #expect(short.body.count == 100)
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
