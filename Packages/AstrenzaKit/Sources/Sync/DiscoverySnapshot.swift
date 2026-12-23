import Foundation
import NostrKit
import RelayCore
import Store
import SyncCore

/// The account's last discovery result, saved when a discovery finishes (decision 0002, "Launch from the stored
/// discovery snapshot"): the next launch, and a restart with new settings, start the home sync from it at once while
/// discovery runs again in the background. JSON in the store's `account_settings` table under its own name, next to
/// the sync settings, so it needs no schema change. The account's profile is not in it: the store holds the kind 0.
public struct DiscoverySnapshot: Hashable, Sendable {
  /// The settings group name in the store.
  public static let storeName = "discovery"
  /// The format written; a snapshot of another one is not used.
  public static let formatVersion = 1

  public var result: DiscoveryResult
  /// When the discovery that found it finished, in Unix seconds (wall clock; shown, never compared).
  public var finishedAt: Int64

  public init(result: DiscoveryResult, finishedAt: Int64) {
    self.result = result
    self.finishedAt = finishedAt
  }

  /// Why a stored snapshot is not used. Anything but a usable one means no snapshot: discovery runs first, as on the
  /// account's first launch.
  public enum Problem: Error, Hashable, Sendable, CustomStringConvertible {
    case notDecodable
    case otherVersion(Int)
    case otherAccount
    /// Not what this code writes (a key that does not parse, a follow listed twice or without its route, a route of an
    /// author neither followed nor the account, an unknown route source): nothing of it is trusted.
    case malformed(String)

    public var description: String {
      switch self {
      case .notDecodable: "the stored discovery snapshot does not decode"
      case .otherVersion(let version): "the stored discovery snapshot has format \(version)"
      case .otherAccount: "the stored discovery snapshot belongs to another account"
      case .malformed(let what): "the stored discovery snapshot is malformed: \(what)"
      }
    }
  }

  // MARK: - Coding

  private struct Header: Decodable {
    let version: Int
  }

  private struct Stored: Codable {
    var version: Int
    var account: String
    var finishedAt: Int64
    var follows: [String]
    var ownReadRelays: [String]
    var routes: [StoredRoute]
  }

  private struct StoredRoute: Codable {
    var author: String
    var relays: [String]
    var source: String
  }

  private static let sources: [RouteSource: String] = [
    .relayList: "relayList", .contactList: "contactList", .nip05: "nip05", .bootstrap: "bootstrap",
  ]

  /// The bytes saved: sorted keys, follows in the result's order, routes by author, so equal results save equal bytes.
  public func encoded() throws -> Data {
    let stored = Stored(
      version: Self.formatVersion, account: result.account.hex, finishedAt: finishedAt,
      follows: result.follows.map(\.hex), ownReadRelays: result.ownReadRelays.map(\.string),
      routes: result.routes.values.sorted { $0.author < $1.author }.map { route in
        StoredRoute(
          author: route.author.hex, relays: route.relays.map(\.string), source: Self.sources[route.source] ?? "")
      })
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(stored)
  }

  /// Reads a stored snapshot for the account. Its relays pass today's rules as discovery's do: an address the route
  /// rule (`RouteDiscovery.usableRelay`) refuses, or an index relay, is dropped, and a route left with no relay takes
  /// the bootstrap route, the router's last step. A bootstrap route takes `bootstrap` as configured now, so a changed
  /// bootstrap list applies at once. Anything else that is wrong makes it unusable. A snapshot written before Home showed
  /// the account's own posts has no route for them: they are read once the discovery in the background found it.
  public static func decode(
    _ data: Data, account: PublicKey, bootstrap: [RelayURL]
  ) -> Result<DiscoverySnapshot, Problem> {
    let decoder = JSONDecoder()
    guard let header = try? decoder.decode(Header.self, from: data) else { return .failure(.notDecodable) }
    guard header.version == formatVersion else { return .failure(.otherVersion(header.version)) }
    guard let stored = try? decoder.decode(Stored.self, from: data) else { return .failure(.notDecodable) }
    guard stored.account == account.hex else { return .failure(.otherAccount) }
    do throws(Problem) {
      let follows = try keys(stored.follows)
      let routes = try routes(
        stored.routes, of: Set(follows).union([account]), fallback: BootstrapRelays.fallback(bootstrap))
      guard follows.allSatisfy({ routes[$0] != nil }) else { throw .malformed("a follow without a route") }
      var result = DiscoveryResult(account: account)
      result.follows = follows
      result.routes = routes
      result.ownReadRelays = usable(stored.ownReadRelays)
      return .success(DiscoverySnapshot(result: result, finishedAt: stored.finishedAt))
    } catch {
      return .failure(error)
    }
  }

  /// The follows' keys, each written as a key writes itself and listed once.
  private static func keys(_ texts: [String]) throws(Problem) -> [PublicKey] {
    var seen: Set<PublicKey> = []
    return try texts.map { text throws(Problem) in
      guard let key = PublicKey(hex: text), key.hex == text else { throw .malformed("a follow's key") }
      guard seen.insert(key).inserted else { throw .malformed("a follow listed twice") }
      return key
    }
  }

  /// One route per author (the follows and the account), with its relays through today's rules; a bootstrap route, or
  /// one left with no relay, reads `fallback`.
  private static func routes(
    _ stored: [StoredRoute], of authors: Set<PublicKey>, fallback: [RelayURL]
  ) throws(Problem) -> [PublicKey: AuthorRoute] {
    var routes: [PublicKey: AuthorRoute] = [:]
    for route in stored {
      guard let author = PublicKey(hex: route.author), author.hex == route.author, authors.contains(author) else {
        throw .malformed("a route of an author not followed")
      }
      guard routes[author] == nil else { throw .malformed("an author with two routes") }
      guard let source = sources.first(where: { $0.value == route.source })?.key else {
        throw .malformed("a route source")
      }
      let relays = usable(route.relays)
      routes[author] =
        source == .bootstrap || relays.isEmpty
        ? AuthorRoute(author: author, relays: fallback, source: .bootstrap)
        : AuthorRoute(author: author, relays: relays, source: source)
    }
    return routes
  }

  /// The relays the route rule takes, normalised, each once, without the index relays.
  private static func usable(_ relays: [String]) -> [RelayURL] {
    var seen: Set<RelayURL> = []
    return relays.compactMap(RouteDiscovery.usableRelay).filter {
      !BootstrapRelays.isIndex($0) && seen.insert($0).inserted
    }
  }
}

extension DiscoveryResult {
  /// The same follows (as a set), own read relays (as a set) and routes with their sources: the home sync would read
  /// the same. The profile is not compared.
  public func readsLike(_ other: DiscoveryResult) -> Bool {
    Set(follows) == Set(other.follows) && Set(ownReadRelays) == Set(other.ownReadRelays) && routes == other.routes
  }
}

extension GRDBStore {
  /// The account's stored discovery snapshot: nil when none was saved, else the snapshot or why it is not used.
  public func discoverySnapshot(
    account: PublicKey, bootstrap: [RelayURL]
  ) throws -> Result<DiscoverySnapshot, DiscoverySnapshot.Problem>? {
    guard let data = try accountSettings(name: DiscoverySnapshot.storeName, account: account) else { return nil }
    return DiscoverySnapshot.decode(data, account: account, bootstrap: bootstrap)
  }

  public func save(_ snapshot: DiscoverySnapshot, account: PublicKey) throws {
    try saveAccountSettings(try snapshot.encoded(), name: DiscoverySnapshot.storeName, account: account)
  }
}
