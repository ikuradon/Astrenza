import Foundation
import NostrKit
import RelayCore
import SyncCore

/// The relays an app and a remote signer meet on.
public enum SignerRelays {
  /// More than this many are not used: each one is a connection that stays open.
  static let limit = 4

  /// The first relays of `texts` that may be used, each once: `wss` only and a public host
  /// (`RouteDiscovery.usableRelay`), since they come from an address somebody wrote or from the signer. The rest of a
  /// long list is not read.
  public static func usable(_ texts: [String]) -> [RelayURL] {
    var relays: [RelayURL] = []
    for text in texts where relays.count < limit {
      guard let relay = RouteDiscovery.usableRelay(text), relay.string.hasPrefix("wss://"), !relays.contains(relay)
      else { continue }
      relays.append(relay)
    }
    return relays
  }

  /// Where the app waits for a signer that scans its code: the first two of its bootstrap relays that are no index
  /// relays, which take only lists and profiles.
  public static func forInvitation(bootstrap: [String]) -> [RelayURL] {
    let own = usable(bootstrap).filter { !BootstrapRelays.isIndex($0) }
    return Array((own.isEmpty ? BootstrapRelays.fallback(BootstrapRelays.defaults) : own).prefix(2))
  }
}

/// `bunker://…`: a remote signer's own address, which its user copied.
public struct BunkerAddress: Sendable {
  public enum Refusal: Error, Hashable, Sendable {
    /// Not `bunker://` and a public key.
    case notAnAddress
    /// It names no relay this app may use.
    case noRelay
  }

  /// The signer's own key, which need not be the account's.
  public let signer: PublicKey
  public let relays: [RelayURL]
  public let secret: ConnectionSecret?

  /// Longer texts are no address.
  private static let maximumLength = 4096

  /// Whether `text` starts like one, so that it is read as one and not as a name.
  public static func isMeant(by text: String) -> Bool {
    trimmed(text).lowercased().hasPrefix("bunker:")
  }

  /// The refusal carries nothing of the text, which may hold a secret.
  public init(_ text: String) throws(Refusal) {
    let text = Self.trimmed(text)
    guard text.utf8.count <= Self.maximumLength, let components = URLComponents(string: text),
      components.scheme?.lowercased() == "bunker", let host = components.host,
      let signer = PublicKey(hex: host.lowercased())
    else { throw .notAnAddress }
    let items = components.queryItems ?? []
    relays = SignerRelays.usable(items.filter { $0.name == "relay" }.compactMap(\.value))
    guard !relays.isEmpty else { throw .noRelay }
    self.signer = signer
    secret = items.first { $0.name == "secret" }?.value.flatMap(ConnectionSecret.init)
  }

  private static func trimmed(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// `nostrconnect://…`: this app's address for one connection, which a remote signer scans or opens. Its text holds the
/// secret, so it is only ever shown and copied on the user's own tap.
public struct SignerInvitation: Sendable {
  public let relays: [RelayURL]
  let secret: ConnectionSecret
  /// What the code shows.
  public let address: String

  public init(client: PublicKey, relays: [RelayURL]) {
    self.relays = relays
    secret = .random()
    let query =
      relays.map { ("relay", $0.string) }
      + [("secret", secret.text), ("perms", SignerPermissions.text), ("name", ClientName.text)]
    address =
      "nostrconnect://\(client.hex)?"
      + query.map { "\($0)=\(Self.escaped($1))" }.joined(separator: "&")
  }

  /// Everything but RFC 3986's unreserved characters is escaped: signers read the query with parsers of their own.
  private static func escaped(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }

  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

extension SignerInvitation: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "SignerInvitation(hidden)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

/// What the signer shows its user. It names the app, never the account.
enum ClientName {
  static let text = "Astrenza"
}
