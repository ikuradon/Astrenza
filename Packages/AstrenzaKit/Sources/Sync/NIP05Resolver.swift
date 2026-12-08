import Foundation
import NostrKit
import RelayCore
import SyncCore
import Synchronization

/// A NIP-05 address that resolved: the key its document names and that key's relays (as written; the router validates
/// them).
public struct NIP05Resolution: Hashable, Sendable {
  public let address: NIP05Address
  public let publicKey: PublicKey
  public let relays: [String]

  public init(address: NIP05Address, publicKey: PublicKey, relays: [String]) {
    self.address = address
    self.publicKey = publicKey
    self.relays = relays
  }
}

/// Why a NIP-05 lookup failed.
public enum NIP05LookupError: Error, Hashable, Sendable {
  /// The domain is not a public host name (an IP literal, `localhost`, a local-use name): nothing was asked.
  case notAPublicHost
  /// The server answered with a redirect, which is never followed (decision 0002, M2b-5: redirects refused).
  case redirectRefused
  /// Only HTTPS is used, also for the final response.
  case notHTTPS
  /// The request failed before an answer (no connection, a name that does not resolve, TLS). It carries no text: a
  /// transport error's description names the document URL, and so the address.
  case network
  /// No answer within the timeout.
  case timedOut
  case status(Int)
  case tooLarge
  /// The body is not a strict NIP-05 JSON document (the parser's reason).
  case invalidDocument(String)
  /// The document does not name the address.
  case nameNotFound
  /// The address names another key than the one it was checked against.
  case otherKey
}

/// Looks up NIP-05 addresses. Production uses `URLSessionNIP05Resolver`; tests use a fake.
public protocol NIP05Resolving: Sendable {
  /// The key and relays the address's document names, verified: the document's name maps to a valid key.
  func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution
}

extension NIP05Resolving {
  /// The relays of the address when it names `publicKey` (the name-to-key check of discovery step 3); throws when it
  /// does not resolve or names another key.
  public func verify(_ address: NIP05Address, names publicKey: PublicKey) async throws(NIP05LookupError) -> [String] {
    let resolution = try await resolve(address)
    guard resolution.publicKey == publicKey else { throw .otherKey }
    return resolution.relays
  }
}

/// NIP-05 over HTTPS (decision 0002, M2b-5; plan 5.2): `https://<domain>/.well-known/nostr.json?name=<name>` on an
/// ephemeral session without cookies or cache, with the app's `User-Agent`, a 10 s timeout, a size cap while the body
/// streams, and the strict JSON reader. Redirects are refused by the session's delegate (`RedirectRefusal`), and a
/// redirect response fails the lookup. The domain must be a public host name (the route rule: no IP literal,
/// `localhost` or local-use name); the check does not resolve names.
public struct URLSessionNIP05Resolver: NIP05Resolving {
  /// Documents larger than this are refused (a document filtered by `?name=` is a few hundred bytes).
  public static let maximumSize = 64 * 1024
  public static let timeout: TimeInterval = 10

  private let userAgent: String
  private let session: URLSession
  let refusal: RedirectRefusal

  public init(userAgent: String) {
    self.init(userAgent: userAgent, timeout: Self.timeout, protocolClasses: nil)
  }

  /// `protocolClasses` serve test responses.
  init(userAgent: String, timeout: TimeInterval, protocolClasses: [AnyClass]?) {
    self.userAgent = userAgent
    let configuration = URLSessionConfiguration.ephemeral
    if let protocolClasses { configuration.protocolClasses = protocolClasses }
    configuration.httpCookieAcceptPolicy = .never
    configuration.httpShouldSetCookies = false
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = timeout
    configuration.timeoutIntervalForResource = timeout
    refusal = RedirectRefusal()
    session = URLSession(configuration: configuration, delegate: refusal, delegateQueue: nil)
  }

  /// The session's configuration (tests check the timeout and cookie policy).
  var sessionConfiguration: URLSessionConfiguration { session.configuration }

  /// The document URL, or nil when the domain is not a public host name.
  public static func documentURL(_ address: NIP05Address) -> URL? {
    guard RouteDiscovery.usableRelay("wss://" + address.domain) != nil else { return nil }
    return URL(string: "https://" + address.domain + address.documentPath)
  }

  public func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution {
    guard let url = Self.documentURL(address) else { throw .notAPublicHost }
    var request = URLRequest(url: url)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    let body: [UInt8]
    do {
      body = try await read(request)
    } catch let error as NIP05LookupError {
      throw error
    } catch let error as URLError where error.code == .timedOut {
      throw .timedOut
    } catch {
      // Never the transport error's text: it names the URL.
      throw .network
    }
    let document: NIP05Document
    do {
      document = try NIP05Document(json: body)
    } catch {
      throw .invalidDocument("\(error)")
    }
    guard let resolved = document.resolve(address) else { throw .nameNotFound }
    return NIP05Resolution(address: address, publicKey: resolved.publicKey, relays: resolved.relays)
  }

  /// The body of a 200 HTTPS response, streamed and stopped at the cap.
  private func read(_ request: URLRequest) async throws -> [UInt8] {
    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse else {
      bytes.task.cancel()
      throw NIP05LookupError.status(0)
    }
    guard !(300..<400).contains(http.statusCode) else {
      bytes.task.cancel()
      throw NIP05LookupError.redirectRefused
    }
    guard http.statusCode == 200 else {
      bytes.task.cancel()
      throw NIP05LookupError.status(http.statusCode)
    }
    guard http.url?.scheme == "https" else {
      bytes.task.cancel()
      throw NIP05LookupError.notHTTPS
    }
    guard response.expectedContentLength <= Int64(Self.maximumSize) else {
      bytes.task.cancel()
      throw NIP05LookupError.tooLarge
    }
    var body: [UInt8] = []
    for try await byte in bytes {
      guard body.count < Self.maximumSize else {
        bytes.task.cancel()
        throw NIP05LookupError.tooLarge
      }
      body.append(byte)
    }
    return body
  }
}

/// The session delegate that refuses every redirect: it answers each with no request, so the session never follows
/// it and hands back the redirect response, which the lookup then fails. It counts the redirects it refused.
final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
  private let count = Mutex(0)

  var refused: Int { count.withLock { $0 } }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    count.withLock { $0 += 1 }
    return nil
  }
}
