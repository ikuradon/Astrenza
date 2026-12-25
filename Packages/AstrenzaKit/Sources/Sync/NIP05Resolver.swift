import Foundation
import HTTPFetch
import NostrKit
import RelayCore
import SyncCore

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
  /// The domain is not a public host name (an IP literal, `localhost`, a local-use name), or it resolves to an
  /// address that is not public: nothing was asked.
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

/// NIP-05 over HTTPS (decision 0002, M2b-5; plan 5.2): `https://<domain>/.well-known/nostr.json?name=<name>` through a
/// `PublicHTTPSLoader` (its own ephemeral session without cookies or cache, every redirect refused, the public host
/// rule) with the app's `User-Agent`, a 10 s timeout, a 64 KiB cap while the body streams, and the strict JSON reader.
public struct URLSessionNIP05Resolver: NIP05Resolving {
  /// Documents larger than this are refused (a document filtered by `?name=` is a few hundred bytes).
  public static let maximumSize = 64 * 1024
  public static let timeout: TimeInterval = 10

  let loader: PublicHTTPSLoader

  public init(userAgent: String, meter: DataUseMeter? = nil) {
    self.init(
      userAgent: userAgent, timeout: Self.timeout, protocolClasses: nil, resolver: SystemHostResolver(), meter: meter)
  }

  /// `protocolClasses` serve test responses and `resolver` answers host names.
  init(
    userAgent: String, timeout: TimeInterval, protocolClasses: [AnyClass]?, resolver: any HostResolving,
    meter: DataUseMeter? = nil
  ) {
    loader = PublicHTTPSLoader(
      userAgent: userAgent, timeout: timeout, protocolClasses: protocolClasses, resolver: resolver,
      meter: meter?.of(.addresses))
  }

  /// The redirects the loader's session refused (tests).
  var refusal: RedirectRefusal { loader.refusal }

  /// The session's configuration (tests check the timeout and cookie policy).
  var sessionConfiguration: URLSessionConfiguration { loader.sessionConfiguration }

  /// The document URL, or nil when the domain is not a public host name.
  public static func documentURL(_ address: NIP05Address) -> URL? {
    guard RouteDiscovery.isPublicHost(address.domain) else { return nil }
    return URL(string: "https://" + address.domain + address.documentPath)
  }

  public func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution {
    guard let url = Self.documentURL(address) else { throw .notAPublicHost }
    let body: Data
    do {
      body = try await loader.load(url, accept: "application/json", maximumSize: Self.maximumSize).body
    } catch {
      throw NIP05LookupError(error)
    }
    let document: NIP05Document
    do {
      document = try NIP05Document(json: Array(body))
    } catch {
      throw .invalidDocument("\(error)")
    }
    guard let resolved = document.resolve(address) else { throw .nameNotFound }
    return NIP05Resolution(address: address, publicKey: resolved.publicKey, relays: resolved.relays)
  }
}

extension NIP05LookupError {
  init(_ error: HTTPSLoadError) {
    switch error {
    case .notHTTPS: self = .notHTTPS
    case .notAPublicHost: self = .notAPublicHost
    case .redirectRefused: self = .redirectRefused
    case .network: self = .network
    case .timedOut: self = .timedOut
    case .status(let code): self = .status(code)
    case .tooLarge: self = .tooLarge
    }
  }
}
