import Foundation
import SyncCore
import Synchronization

/// Why a load failed. No case carries text: a transport error's description names the URL, and a URL from a profile or
/// a note must not reach a log.
public enum HTTPSLoadError: Error, Hashable, Sendable {
  /// Not an HTTPS URL, or one with user information.
  case notHTTPS
  /// The host is not a public host name (an IP literal, `localhost`, a local-use name): nothing was asked.
  case notAPublicHost
  /// The server answered with a redirect, which is never followed.
  case redirectRefused
  /// The request failed before an answer (no connection, TLS, a name that does not resolve).
  case network
  /// No answer within the timeout.
  case timedOut
  /// An answer other than 200.
  case status(Int)
  /// The body, declared or streamed, is larger than the cap of the load.
  case tooLarge
}

/// What a load returned: the body of a 200 HTTPS response and its declared media type.
public struct HTTPSResource: Sendable, Hashable {
  public let body: Data
  /// The `Content-Type` without parameters, lower-cased (`image/png`), when the server sent one.
  public let mediaType: String?

  public init(body: Data, mediaType: String?) {
    self.body = body
    self.mediaType = mediaType
  }
}

/// Loads untrusted URLs (avatars, images, NIP-05 documents; decision 0002, "Loads from untrusted URLs") on its own
/// session: HTTPS only, a public host by the route rule (`RouteDiscovery.isPublicHost`) checked before anything is
/// asked, every redirect refused by the session's delegate, a size cap per load while the body streams, a timeout, no
/// cookies and no URL cache, so nothing is shared with another session and nothing is kept on disk.
///
/// Redirects are refused rather than checked and followed: the delegate would have to check the next host in its
/// callback, and a public host that redirects to the local network is exactly what this loader exists to refuse.
/// Callers that cache (the image cache) keep their own cache over this loader.
public final class PublicHTTPSLoader: Sendable {
  public static let defaultTimeout: TimeInterval = 10

  private let userAgent: String
  private let session: URLSession
  package let refusal: RedirectRefusal

  public convenience init(userAgent: String, timeout: TimeInterval = PublicHTTPSLoader.defaultTimeout) {
    self.init(userAgent: userAgent, timeout: timeout, protocolClasses: nil)
  }

  /// `protocolClasses` serve test responses (no network in tests).
  package init(userAgent: String, timeout: TimeInterval, protocolClasses: [AnyClass]?) {
    self.userAgent = userAgent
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
  /// in the host is refused too). Nil otherwise.
  public static func loadableURL(_ url: URL) -> URL? {
    guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
      let host = url.host(percentEncoded: true), RouteDiscovery.isPublicHost(host)
    else { return nil }
    return url
  }

  /// The body of `url`, at most `maximumSize` bytes. `accept` is the request's `Accept` header.
  public func load(_ url: URL, accept: String, maximumSize: Int) async throws(HTTPSLoadError) -> HTTPSResource {
    guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else { throw .notHTTPS }
    guard Self.loadableURL(url) != nil else { throw .notAPublicHost }
    var request = URLRequest(url: url)
    request.setValue(accept, forHTTPHeaderField: "Accept")
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    do {
      return try await read(request, maximumSize: maximumSize)
    } catch let error as HTTPSLoadError {
      throw error
    } catch let error as URLError where error.code == .timedOut {
      throw .timedOut
    } catch {
      // Never the transport error's text: it names the URL.
      throw .network
    }
  }

  /// The body of a 200 HTTPS response, streamed and stopped at the cap.
  private func read(_ request: URLRequest, maximumSize: Int) async throws -> HTTPSResource {
    let (bytes, response) = try await session.bytes(for: request)
    func fail(_ error: HTTPSLoadError) -> HTTPSLoadError {
      bytes.task.cancel()
      return error
    }
    guard let http = response as? HTTPURLResponse else { throw fail(.status(0)) }
    guard !(300..<400).contains(http.statusCode) else { throw fail(.redirectRefused) }
    guard http.statusCode == 200 else { throw fail(.status(http.statusCode)) }
    guard http.url?.scheme?.lowercased() == "https" else { throw fail(.notHTTPS) }
    guard response.expectedContentLength <= Int64(maximumSize) else { throw fail(.tooLarge) }
    var body = Data()
    if response.expectedContentLength > 0 { body.reserveCapacity(Int(response.expectedContentLength)) }
    for try await byte in bytes {
      guard body.count < maximumSize else { throw fail(.tooLarge) }
      body.append(byte)
    }
    let mediaType = http.mimeType?.lowercased()
    return HTTPSResource(body: body, mediaType: mediaType)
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
