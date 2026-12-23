import Foundation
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

/// What a load returned: the body of a 200 HTTPS response (or 201 for an upload) and its declared media type.
public struct HTTPSResource: Sendable, Hashable {
  public let body: Data
  /// The `Content-Type` without parameters, lower-cased (`image/png`), when the server sent one.
  public let mediaType: String?
  /// The address that answered: the last redirect's target, when the load followed one.
  public let url: URL?

  public init(body: Data, mediaType: String?, url: URL? = nil) {
    self.body = body
    self.mediaType = mediaType
    self.url = url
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
  package let refusal: RedirectRefusal

  public convenience init(userAgent: String, timeout: TimeInterval = PublicHTTPSLoader.defaultTimeout) {
    self.init(userAgent: userAgent, timeout: timeout, protocolClasses: nil, resolver: SystemHostResolver())
  }

  /// `protocolClasses` serve test responses and `resolver` answers host names (no network in tests); `deadline`
  /// replaces the wait for the timeout.
  package init(
    userAgent: String, timeout: TimeInterval, protocolClasses: [AnyClass]?, resolver: any HostResolving,
    deadline: (@Sendable () async -> Void)? = nil
  ) {
    self.userAgent = userAgent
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
    configuration.timeoutIntervalForResource = timeout
    refusal = RedirectRefusal()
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
  /// The session's own timeouts (the same length, for the request alone) stay as a second bound.
  public func load(
    _ url: URL, accept: String, maximumSize: Int, redirects: Int = 0
  ) async throws(HTTPSLoadError) -> HTTPSResource {
    try await load(url, Limits(accept: accept, maximumSize: maximumSize, prefixOnly: false, redirects: redirects))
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

  /// What a load asks for and where it stops.
  private struct Limits {
    let accept: String
    let maximumSize: Int
    let prefixOnly: Bool
    let redirects: Int
    /// What is sent with the request; nil: a load.
    var upload: HTTPSUpload?
  }

  private func load(_ url: URL, _ limits: Limits) async throws(HTTPSLoadError) -> HTTPSResource {
    let deadline = deadline
    let outcome = await withTaskGroup(of: Result<HTTPSResource, HTTPSLoadError>?.self) { group in
      group.addTask {
        await self.checkedLoad(url, limits)
      }
      group.addTask {
        await deadline()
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
    var request = URLRequest(url: url)
    request.setValue(limits.accept, forHTTPHeaderField: "Accept")
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    if let upload = limits.upload {
      request.httpMethod = "PUT"
      request.httpBody = upload.body
      request.setValue(upload.mediaType, forHTTPHeaderField: "Content-Type")
      for (name, value) in upload.headers { request.setValue(value, forHTTPHeaderField: name) }
    }
    do {
      return try await read(request, limits)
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
    let (maximumSize, prefixOnly) = (limits.maximumSize, limits.prefixOnly)
    let (bytes, response) = try await session.bytes(for: request)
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
    guard http.statusCode == 200 || (limits.upload != nil && http.statusCode == 201) else {
      throw fail(.status(http.statusCode))
    }
    guard http.url?.scheme?.lowercased() == "https" else { throw fail(.notHTTPS) }
    guard prefixOnly || response.expectedContentLength <= Int64(maximumSize) else { throw fail(.tooLarge) }
    var body = Data()
    if response.expectedContentLength > 0 {
      body.reserveCapacity(Int(min(response.expectedContentLength, Int64(maximumSize))))
    }
    for try await byte in bytes {
      guard body.count < maximumSize else {
        guard prefixOnly else { throw fail(.tooLarge) }
        bytes.task.cancel()
        break
      }
      body.append(byte)
    }
    let mediaType = http.mimeType?.lowercased()
    return .resource(HTTPSResource(body: body, mediaType: mediaType, url: request.url))
  }
}

/// The session delegate that refuses every redirect: it answers each with no request, so the session never follows
/// it and hands back the redirect response, which the load then fails. It counts the redirects it refused.
package final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
  private let count = Mutex(0)

  package var refused: Int { count.withLock { $0 } }

  package func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    count.withLock { $0 += 1 }
    return nil
  }
}

/// Resumes a continuation with the first answer it is given and ignores the rest (an answer may come before the
/// continuation is there, from a cancellation).
private final class FirstAnswer<Value: Sendable>: Sendable {
  private struct State {
    var continuation: CheckedContinuation<Value, Never>?
    var answer: Value?
    var resumed = false
  }

  private let state = Mutex(State())

  func start(_ continuation: CheckedContinuation<Value, Never>) {
    let early: Value? = state.withLock { state in
      guard !state.resumed else { return nil }
      if let answer = state.answer {
        state.resumed = true
        return answer
      }
      state.continuation = continuation
      return nil
    }
    if let early { continuation.resume(returning: early) }
  }

  func answer(_ value: Value) {
    let continuation: CheckedContinuation<Value, Never>? = state.withLock { state in
      guard !state.resumed, state.answer == nil else { return nil }
      guard let continuation = state.continuation else {
        state.answer = value
        return nil
      }
      state.resumed = true
      state.continuation = nil
      return continuation
    }
    continuation?.resume(returning: value)
  }
}
