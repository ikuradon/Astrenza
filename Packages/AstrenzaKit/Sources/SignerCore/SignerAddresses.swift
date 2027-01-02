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
  public static func usable(_ texts: [String]) -> [RelayURL] { usable(texts, orOnThisDevice: false) }

  /// `orOnThisDevice`: also an address of this device, where a signer that is another app listens. Only for what the
  /// user entered (`BunkerAddress`) and the connection kept from it. Nothing outside this module can ask for it, so no
  /// wallet, relay list, post or signer's answer leads the app there.
  static func usable(_ texts: [String], orOnThisDevice: Bool) -> [RelayURL] {
    var relays: [RelayURL] = []
    for text in texts where relays.count < limit {
      guard let relay = RouteDiscovery.usableRelay(text) ?? (orOnThisDevice ? onThisDevice(text) : nil),
        relay.string.hasPrefix("wss://"), !relays.contains(relay)
      else { continue }
      relays.append(relay)
    }
    return relays
  }

  /// Where a signer that was asked on `old` is asked once it named `new`. An address of this device stays: the user
  /// entered it, and what a signer names is never taken for one.
  public static func named(_ new: [RelayURL], after old: [RelayURL]) -> [RelayURL] {
    Array((old.filter(\.isOnThisDevice) + new).prefix(limit))
  }

  private static func onThisDevice(_ text: String) -> RelayURL? {
    guard text.utf8.count <= 256, let relay = RelayURL(normalizing: text), relay.isOnThisDevice else { return nil }
    return relay
  }

  /// The signer is an app on this device, whose relay it is too: it is asked without a network.
  public static func areOnThisDevice(_ relays: some Collection<RelayURL>) -> Bool {
    !relays.isEmpty && relays.allSatisfy(\.isOnThisDevice)
  }

  /// Where the app waits for a signer that scans its code: the first two of its bootstrap relays that are no index
  /// relays, which take only lists and profiles.
  public static func forInvitation(bootstrap: [String]) -> [RelayURL] {
    let own = usable(bootstrap).filter { !BootstrapRelays.isIndex($0) }
    return Array((own.isEmpty ? BootstrapRelays.fallback(BootstrapRelays.defaults) : own).prefix(2))
  }
}

extension RelayURL {
  /// `wss`, exactly `127.0.0.1` or `localhost`, a port when there is one, and nothing else. No other spelling of the
  /// same address and no other network of the user's.
  public var isOnThisDevice: Bool {
    guard let host = ["wss://127.0.0.1", "wss://localhost"].first(where: string.hasPrefix) else { return false }
    let rest = string.dropFirst(host.count)
    guard !rest.isEmpty else { return true }
    let port = rest.dropFirst()
    return rest.first == ":" && port.allSatisfy { $0.isASCII && $0.isNumber }
      && (1...65_535).contains(Int(port) ?? 0)
  }
}

/// `bunker://…`: a remote signer's own address, which its user copied. Made only from what they entered: it may name
/// this device (`SignerRelays.usable(_:orOnThisDevice:)`).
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

  /// Whether a secret stands in `text` as such an address has it, whatever else is wrong with the text: whoever reads it
  /// can ask the signer, or a wallet whose address is written the same way. `init` reads a name with its letters escaped
  /// too, so each escape that is whole counts as its letter here, also in an address that is still being typed.
  public static func holdsSecret(_ text: String) -> Bool {
    let plain = text.replacing(#/%[0-9A-Fa-f]{2}/#) { String($0.output).removingPercentEncoding ?? "" }
    return plain.range(of: "secret=", options: .caseInsensitive) != nil
  }

  /// The refusal carries nothing of the text, which may hold a secret.
  public init(_ text: String) throws(Refusal) {
    let text = Self.trimmed(text)
    guard text.utf8.count <= Self.maximumLength, let components = URLComponents(string: text),
      components.scheme?.lowercased() == "bunker", let host = components.host,
      let signer = PublicKey(hex: host.lowercased())
    else { throw .notAnAddress }
    let items = components.queryItems ?? []
    relays = SignerRelays.usable(items.filter { $0.name == "relay" }.compactMap(\.value), orOnThisDevice: true)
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
