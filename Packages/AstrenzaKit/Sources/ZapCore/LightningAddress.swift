import Foundation
import NostrKit
import SyncCore

/// Where a person takes zaps: the address server's page about them, as their profile names it.
public struct LightningAddress: Hashable, Sendable {
  /// `https`, with a public host.
  public let url: URL
  /// What a person is shown: `name@example.com`, or the host when the profile gives only the page.
  public let text: String

  /// `name@example.com`; nil for a page, which has no name.
  public var named: String? { text.contains("@") ? text : nil }

  /// The profile's `lud16`, else its `lud06`. Each is read in either form: people mix them up.
  public init?(profile content: String) {
    guard let profile = ProfileContent(content) else { return nil }
    let written = [profile["lud16"], profile["lud06"]].compactMap(\.self)
    guard let address = written.lazy.compactMap({ LightningAddress($0) }).first else { return nil }
    self = address
  }

  /// `name@example.com` (LUD-16) or `lnurl1…` (LUD-01). Nil for anything else, and for a page that may not be asked.
  public init?(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard let address = Self.named(text) ?? Self.encoded(text) else { return nil }
    self = address
  }

  private init(url: URL, text: String) {
    (self.url, self.text) = (url, text)
  }

  private static func named(_ text: String) -> LightningAddress? {
    let parts = text.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, parts[0].utf8.count <= 64, parts[1].utf8.count <= 253,
      parts[0].unicodeScalars.allSatisfy(nameCharacters.contains),
      parts[1].unicodeScalars.allSatisfy(hostCharacters.contains),
      let url = URL(string: "https://\(parts[1])\(namedPages)\(parts[0])").flatMap(PublicURL.loadable)
    else { return nil }
    return LightningAddress(url: url, text: text)
  }

  private static func encoded(_ text: String) -> LightningAddress? {
    guard let (prefix, data) = Bech32.decode(text), prefix == "lnurl",
      let url = String(validating: data, as: UTF8.self).flatMap(URL.init(string:)).flatMap(PublicURL.loadable),
      let host = url.host(percentEncoded: true)
    else { return nil }
    return LightningAddress(url: url, text: host.lowercased())
  }

  private static let nameCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_.+")
  private static let hostCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-.:")

  /// The page as a zap request names it (LUD-01).
  public var lnurl: String { Bech32.encode(hrp: "lnurl", data: Array(url.absoluteString.utf8)) }

  /// Whether both name the same page, however each is written.
  func isSamePage(as other: LightningAddress) -> Bool { page == other.page }

  /// Scheme and host are the same in either case, and so is a name, which has no upper case (LUD-16); other clients
  /// write the profile's as they find it.
  private var page: String {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
    if components.path.hasPrefix(Self.namedPages) { return url.absoluteString.lowercased() }
    components.scheme = components.scheme?.lowercased()
    components.host = components.host?.lowercased()
    return components.string ?? url.absoluteString
  }

  private static let namedPages = "/.well-known/lnurlp/"
}
