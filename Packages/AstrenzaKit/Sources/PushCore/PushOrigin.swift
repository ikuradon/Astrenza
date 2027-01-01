import Foundation
import SyncCore

/// The address of a push server or of the bridge to Apple: an `https` origin on a public host (NIP-WP, "Gateway
/// identity"). Two servers are the same when their origins are.
public struct PushOrigin: Hashable, Comparable, Sendable {
  /// The host in lower case, with its port when that is not the usual one: as it is shown and stored.
  public let name: String

  /// From what a person typed, or what a relay or a build setting names; `https://` may be left out, and a path says
  /// nothing. Nil when it is nothing the app may ask.
  public init?(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let written = text.contains("://") ? text : "https://" + text
    guard text.utf8.count <= 300, let url = URL(string: written, encodingInvalidCharacters: false),
      let loadable = PublicURL.loadable(url), let host = loadable.host(percentEncoded: true)?.lowercased()
    else { return nil }
    name = host + (loadable.port.map { $0 == 443 ? "" : ":\($0)" } ?? "")
  }

  /// `https://push.example.com`.
  public var string: String { "https://" + name }

  var host: String { name.split(separator: ":").first.map(String.init) ?? name }

  var hasUsualPort: Bool { !name.contains(":") }

  func url(_ path: String) -> URL? { URL(string: string + path) }

  public static func < (one: Self, other: Self) -> Bool { one.name < other.name }
}
