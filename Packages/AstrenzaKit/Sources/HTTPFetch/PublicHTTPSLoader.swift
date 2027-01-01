import Foundation
import RelayCore
import SyncCore
import Synchronization

/// Why a load failed. No case carries text: a transport error's description names the URL, and a URL from a profile or
/// a note must not reach a log.
public enum HTTPSLoadError: Error, Hashable, Sendable {
  /// Not an HTTPS URL, or one with user information.
  case notHTTPS
  /// The host is not a public host name (an IP literal, `localhost`, a local-use name), or it resolves to an address
  /// that is not public (`HostAddress.isPublic`): nothing was asked.
  case notAPublicHost
  /// The server answered with a redirect, and the load follows none, or no more.
  case redirectRefused
  /// The request failed before an answer (no connection, TLS, a name that does not resolve).
  case network
  /// No answer within the timeout.
  case timedOut
  /// An answer other than 200, or for an upload 201.
  case status(Int)
  /// The body, declared or streamed, is larger than the cap of the load.
  case tooLarge
}

/// What a load returned: the body of a 200 HTTPS response (or 201 for an upload) and its declared media type; from
/// `PublicHTTPSLoader.ask(_:headers:reading:maximumSize:)` any other answer too, without its body, and with it from a load
/// of `anyStatus`.
public struct HTTPSResource: Sendable, Hashable {
  public let body: Data
  /// The `Content-Type` without parameters, lower-cased (`image/png`), when the server sent one.
  public let mediaType: String?
  /// The character set the `Content-Type` names, as the server wrote it.
  public let charset: String?
  /// The address that answered: the last redirect's target, when the load followed one.
  public let url: URL?
  public let status: Int
  /// The headers that were asked for, by their name in lower case.
  public let headers: [String: String]

  public init(
    body: Data, mediaType: String?, charset: String? = nil, url: URL? = nil, status: Int = 200,
    headers: [String: String] = [:]
  ) {
    self.body = body
    self.mediaType = mediaType
    self.charset = charset
    self.url = url
    self.status = status
    self.headers = headers
  }
}

/// What an upload sends (`PublicHTTPSLoader.upload(_:to:maximumSize:)`).
public struct HTTPSUpload: Sendable {
  public let body: Data
  public let mediaType: String
  /// Further headers, by name.
  public let headers: [String: String]

  public init(body: Data, mediaType: String, headers: [String: String] = [:]) {
    self.body = body
    self.mediaType = mediaType
    self.headers = headers
  }
}

/// A request with a method, headers and JSON for one server alone.
public struct HTTPSCall: Sendable {
  let method: String
  let url: URL
  let headers: [String: String]
  let json: Data?

  public init(_ method: String, _ url: URL, headers: [String: String], json: Data?) {
    (self.method, self.url, self.headers, self.json) = (method, url, headers, json)
  }
}

/// Loads untrusted URLs (avatars, images, NIP-05 and NIP-11 documents; decision 0002, "Loads from untrusted URLs") on
/// its own session: HTTPS only, a public host checked before anything is asked (the name by the route rule, then every
/// address it resolves to, `RouteDiscovery.verdict(forHost:resolver:)`), every redirect refused by the session's
/// delegate, a size cap per load while the body streams, one deadline for the host check and the request together, no
/// cookies and no URL cache, so nothing is shared with another session and nothing is kept on disk.
///
/// The session follows no redirect: a public host that redirects to the local network is exactly what this loader exists
/// to refuse. A load that may follow some (pictures and link pages, whose usual hosts redirect to their CDN) asks for
/// the target as for a new URL, with every check above, within the same deadline.
/// Callers that cache (the image cache) keep their own cache over this loader.
public final class PublicHTTPSLoader: Sendable {
  public static let defaultTimeout: TimeInterval = 10
  /// The redirects a picture's or a link page's load follows, one after the other.
  public static let pictureRedirects = 3

  private let userAgent: String
  private let session: URLSession
  private let resolver: any HostResolving
  /// Returns when a load has run out of time (by default after the timeout), counted from the start of its host check.
  /// It returns early when it is cancelled, which is when the load ended first.
  private let deadline: @Sendable () async -> Void
  private let bodyTimeout: TimeInterval
  package let refusal: RedirectRefusal

  /// `bodyTimeout`: how much longer a load may take whose answer began within `timeout`. A server that says nothing is
  /// then told from a slow line soon. `meter`: counts what the loads take.
  public convenience init(
    userAgent: String, timeout: TimeInterval = PublicHTTPSLoader.defaultTimeout, bodyTimeout: TimeInterval = 0,
    meter: SourceMeter? = nil
  ) {
    self.init(
      userAgent: userAgent, timeout: timeout, bodyTimeout: bodyTimeout, protocolClasses: nil,
      resolver: SystemHostResolver(), meter: meter)
  }

  /// `protocolClasses` serve test responses and `resolver` answers host names (no network in tests); `deadline`
  /// replaces the wait for the timeout.
  package init(
    userAgent: String, timeout: TimeInterval, bodyTimeout: TimeInterval = 0, protocolClasses: [AnyClass]?,
    resolver: any HostResolving, deadline: (@Sendable () async -> Void)? = nil, meter: SourceMeter? = nil
  ) {
    self.userAgent = userAgent
    self.bodyTimeout = bodyTimeout
    self.resolver = resolver
    self.deadline = deadline ?? { try? await Task.sleep(for: .seconds(timeout)) }
    let configuration = URLSessionConfiguration.ephemeral
    if let protocolClasses { configuration.protocolClasses = protocolClasses }
    configuration.httpCookieAcceptPolicy = .never
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = timeout
    configuration.timeoutIntervalForResource = timeout + bodyTimeout
    refusal = RedirectRefusal(meter: meter)
    session = URLSession(configuration: configuration, delegate: refusal, delegateQueue: nil)
  }

  deinit {
    session.invalidateAndCancel()
  }

  /// The session's configuration (tests check the timeout, cookie and cache policy).
  package var sessionConfiguration: URLSessionConfiguration { session.configuration }

  /// The URL as it may be asked for: HTTPS, no user information, and a public host name as written (a percent escape
  /// in the host is refused too). Nil otherwise. The rule is SyncCore's (`PublicURL.loadable`), so pure code applies it
  /// too.
  public static func loadableURL(_ url: URL) -> URL? {
    PublicURL.loadable(url)
  }

  /// The body of `url`, at most `maximumSize` bytes. `accept` is the request's `Accept` header, `redirects` how many
  /// redirects it follows, each target checked as `url` is (none unless the caller says so). The host check and the
  /// request share one deadline: a load that has not finished by then fails with `.timedOut`, whichever step it is in.
  /// The session's own timeouts (the same length, for the request alone) stay as a second bound. `anyStatus`: what the
  /// server wrote counts whatever the status is, for protocols that give it no meaning; of an answer other than 200 the
  /// first `maximumSize` bytes are read.
  public func load(
    _ url: URL, accept: String, maximumSize: Int, redirects: Int = 0, anyStatus: Bool = false
  ) async throws(HTTPSLoadError) -> HTTPSResource {
    try await load(
      url,
      Limits(
        accept: accept, maximumSize: maximumSize, prefixOnly: false, redirects: redirects, anyStatus: anyStatus))
  }

  /// The first `maximumSize` bytes of the body of `url`; the rest is not read (a link preview needs only the page's
  /// head). Every other rule is `load(_:accept:maximumSize:)`'s.
  public func loadPrefix(
    _ url: URL, accept: String, maximumSize: Int, redirects: Int = 0
  ) async throws(HTTPSLoadError) -> HTTPSResource {
    try await load(url, Limits(accept: accept, maximumSize: maximumSize, prefixOnly: true, redirects: redirects))
  }

  /// Sends `upload` to `url` with PUT and returns the answer, at most `maximumSize` bytes of it. The rules of
  /// `load(_:accept:maximumSize:redirects:)` hold, and no redirect is followed: what is uploaded goes to the server
  /// that was named, or nowhere. An answer of 201 counts like one of 200.
  public func upload(
    _ upload: HTTPSUpload, to url: URL, maximumSize: Int
  ) async throws(HTTPSLoadError) -> HTTPSResource {
    try await load(
      url, Limits(accept: "application/json", maximumSize: maximumSize, prefixOnly: false, redirects: 0, upload: upload)
    )
  }

  /// One GET to a server the user named in the settings, with `headers` for it alone, or with `json` a POST of that.
  /// Unlike a load's, its answer counts whatever its status is, with the headers that `reading` names and, when it is a
  /// 200, its body. The rules of `load(_:accept:maximumSize:redirects:)` hold, and no redirect is followed: the headers
  /// go to the server that was named, or nowhere.
  public func ask(
    _ url: URL, headers: [String: String], json: Data? = nil, reading: [String], maximumSize: Int
  ) async throws(HTTPSLoadError) -> HTTPSResource {
    let upload = json.map { HTTPSUpload(body: $0, mediaType: "application/json") }
    return try await load(
      url,
      Limits(
        accept: "*/*", maximumSize: maximumSize, prefixOnly: false, redirects: 0, upload: upload, headers: headers,
        reading: reading))
  }

  /// One request of any method to a server the user chose. Its answer counts whatever its status is, with its body, which
  /// says why something was refused, and the headers that `reading` names. The rules of
  /// `load(_:accept:maximumSize:redirects:)` hold, and no redirect is followed: what is sent goes to the server that was
  /// named, or nowhere.
  public func call(
    _ call: HTTPSCall, reading: [String], maximumSize: Int
  ) async throws(HTTPSLoadError) -> HTTPSResource {
    try await load(
      call.url,
      Limits(
        accept: "application/json", maximumSize: maximumSize, prefixOnly: false, redirects: 0, anyStatus: true,
        upload: call.json.map { HTTPSUpload(body: $0, mediaType: "application/json") }, headers: call.headers,
        reading: reading, method: call.method))
  }

  /// What a load asks for and where it stops.
  private struct Limits {
    let accept: String
    let maximumSize: Int
    let prefixOnly: Bool
    let redirects: Int
    var anyStatus = false
    /// What is sent with the request; nil: a load.
    var upload: HTTPSUpload?
    var headers: [String: String] = [:]
    /// The answer's headers that are wanted; not nil: any status is an answer.
    var reading: [String]?
    /// Nil: GET, or what sends an upload.
    var method: String?
    /// Set once the answer's head is there.
    let answered = Flag()

    func request(_ url: URL, userAgent: String) -> URLRequest {
      var request = URLRequest(url: url)
      request.setValue(accept, forHTTPHeaderField: "Accept")
      request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
      for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
      if let method { request.httpMethod = method }
      if let upload {
        request.httpMethod = method ?? (reading == nil ? "PUT" : "POST")
        request.httpBody = upload.body
        request.setValue(upload.mediaType, forHTTPHeaderField: "Content-Type")
        for (name, value) in upload.headers { request.setValue(value, forHTTPHeaderField: name) }
      }
      return request
    }

    /// Whether an answer of this status brings what the load wants, its body.
    func wantsBody(_ status: Int) -> Bool { status == 200 || anyStatus || (upload != nil && status == 201) }

    func headers(of answer: HTTPURLResponse) -> [String: String] {
      var headers: [String: String] = [:]
      for name in reading ?? [] { headers[name.lowercased()] = answer.value(forHTTPHeaderField: name) }
      return headers
    }
  }

  private func load(_ url: URL, _ limits: Limits) async throws(HTTPSLoadError) -> HTTPSResource {
    let (deadline, bodyTimeout) = (deadline, bodyTimeout)
    let outcome = await withTaskGroup(of: Result<HTTPSResource, HTTPSLoadError>?.self) { group in
      group.addTask {
        await self.checkedLoad(url, limits)
      }
      group.addTask {
        await deadline()
        if bodyTimeout > 0, limits.answered.isSet { try? await Task.sleep(for: .seconds(bodyTimeout)) }
        // Cancelled: the load ended first, or the caller cancelled it, and the load's own answer counts.
        return Task.isCancelled ? nil : .failure(.timedOut)
      }
      var first: Result<HTTPSResource, HTTPSLoadError>?
      for await answer in group where first == nil {
        first = answer
        if answer != nil { group.cancelAll() }
      }
      return first ?? .failure(.network)
    }
    return try outcome.get()
  }

  private func checkedLoad(_ url: URL, _ limits: Limits) async -> Result<HTTPSResource, HTTPSLoadError> {
    var url = url
    var redirects = limits.redirects
    do throws(HTTPSLoadError) {
      while true {
        switch try await checkedRead(url, limits) {
        case .resource(let resource): return .success(resource)
        case .redirect(let target):
          guard redirects > 0, let target else { return .failure(.redirectRefused) }
          redirects -= 1
          url = target
        }
      }
    } catch {
      return .failure(error)
    }
  }

  private enum Answer {
    case resource(HTTPSResource)
    /// Where the answer sends the load, unless it names no usable address.
    case redirect(to: URL?)
  }

  /// The checks of the URL and its host, then the request. Cancelling it (the deadline, or the caller) ends either step
  /// at once.
  private func checkedRead(_ url: URL, _ limits: Limits) async throws(HTTPSLoadError) -> Answer {
    guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else { throw .notHTTPS }
    guard Self.loadableURL(url) != nil, let host = url.host(percentEncoded: true) else { throw .notAPublicHost }
    switch await checkHost(host) {
    case .publicHost: break
    case .notAPublicName, .resolvesToALocalAddress: throw .notAPublicHost
    case .unresolved: throw .network
    }
    do {
      return try await read(limits.request(url, userAgent: userAgent), limits)
    } catch let error as HTTPSLoadError {
      throw error
    } catch let error as URLError where error.code == .timedOut {
      throw .timedOut
    } catch {
      // Never the transport error's text: it names the URL.
      throw .network
    }
  }

  /// The host rule's verdict, or `.unresolved` when the load is cancelled (by the caller or the deadline) before the
  /// resolver answers. The resolver is not awaited past that: the system resolver cannot be cancelled.
  private func checkHost(_ host: String) async -> PublicHostVerdict {
    let first = FirstAnswer<PublicHostVerdict>()
    let resolver = resolver
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        first.start(continuation)
        Task { first.answer(await RouteDiscovery.verdict(forHost: host, resolver: resolver)) }
      }
    } onCancel: {
      first.answer(.unresolved)
    }
  }

  /// The body of a 200 HTTPS response, streamed and stopped at the cap: refused past it, or with `prefixOnly` cut there.
  /// A redirect's target is read from the answer, not followed here.
  private func read(_ request: URLRequest, _ limits: Limits) async throws -> Answer {
    let maximumSize = limits.maximumSize
    let sending = limits.upload.flatMap { _ in LoadProgress.listener.map { SentBody($0, refusal: refusal) } }
    let (bytes, response) = try await session.bytes(for: request, delegate: sending)
    limits.answered.set()
    func fail(_ error: HTTPSLoadError) -> HTTPSLoadError {
      bytes.task.cancel()
      return error
    }
    guard let http = response as? HTTPURLResponse else { throw fail(.status(0)) }
    if (300..<400).contains(http.statusCode) {
      bytes.task.cancel()
      let target = http.value(forHTTPHeaderField: "Location").flatMap { URL(string: $0, relativeTo: request.url) }
      return .redirect(to: target?.absoluteURL)
    }
    let headers = limits.headers(of: http)
    guard limits.wantsBody(http.statusCode) else {
      guard limits.reading != nil else { throw fail(.status(http.statusCode)) }
      bytes.task.cancel()
      return .resource(HTTPSResource(body: Data(), mediaType: nil, status: http.statusCode, headers: headers))
    }
    guard http.url?.scheme?.lowercased() == "https" else { throw fail(.notHTTPS) }
    let prefixOnly = limits.prefixOnly || limits.anyStatus && http.statusCode != 200
    guard prefixOnly || response.expectedContentLength <= Int64(maximumSize) else { throw fail(.tooLarge) }
    var body = Data()
    if response.expectedContentLength > 0 {
      body.reserveCapacity(Int(min(response.expectedContentLength, Int64(maximumSize))))
    }
    let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
    // Of an upload the answer is no news.
    var arriving = ArrivingBody(
      limits.upload == nil ? response.expectedContentLength : 0, isEncoded: encoding != "identity")
    for try await byte in bytes {
      guard body.count < maximumSize else {
        guard prefixOnly else { throw fail(.tooLarge) }
        bytes.task.cancel()
        break
      }
      body.append(byte)
      arriving.came(body.count)
    }
    let mediaType = http.mimeType?.lowercased()
    return .resource(
      HTTPSResource(
        body: body, mediaType: mediaType, charset: http.textEncodingName, url: request.url, status: http.statusCode,
        headers: headers))
  }
}

/// Goes up once and stays up.
private final class Flag: Sendable {
  private let value = Mutex(false)

  var isSet: Bool { value.withLock { $0 } }

  func set() { value.withLock { $0 = true } }
}
