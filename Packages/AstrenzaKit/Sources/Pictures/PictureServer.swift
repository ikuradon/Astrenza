import Foundation
import NostrKit
import SyncCore

/// A Blossom server pictures are uploaded to: an `https` address on a public host. Its endpoints are at the root of the
/// host (BUD-01), so a path in what was typed or listed says nothing and is dropped.
public struct PictureServer: Hashable, Sendable {
  /// An account's own list of servers (BUD-03), the one it trusts most first.
  public static let listKind = 10_063

  /// The host in lower case, which an upload's authorization names.
  public let host: String
  /// The host as it is shown and stored, with its port when that is not the usual one.
  public let name: String
  let uploadAddress: URL

  /// From what a person typed or a list says; `https://` may be left out. Nil when it is no server the app may ask.
  public init?(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let written = text.contains("://") ? text : "https://" + text
    guard let url = URL(string: written, encodingInvalidCharacters: false), let loadable = PublicURL.loadable(url),
      let host = loadable.host(percentEncoded: true)?.lowercased()
    else { return nil }
    let name = host + (loadable.port.map { $0 == 443 ? "" : ":\($0)" } ?? "")
    guard let upload = URL(string: "https://\(name)/upload") else { return nil }
    (self.host, self.name, uploadAddress) = (host, name, upload)
  }

  /// The first server on the account's own list that the app may ask.
  public init?(list: Event) {
    guard list.kind == Self.listKind,
      let first = list.tags(named: "server").lazy.compactMap({ $0.value.flatMap(PictureServer.init) }).first
    else { return nil }
    self = first
  }
}
