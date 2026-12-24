import Foundation
import SyncCore

/// The user's preview server, "Preview server" in the settings: it hands over small copies of pictures from anywhere
/// (docs/spec.md, "Preview server"). An `https` address on a public host. Not where the user's own pictures are
/// uploaded to: that is `PictureServer`, the settings' "Upload server".
public struct MediaServerAddress: Hashable, Sendable {
  /// In lower case: what the sign-in names. It is the one the person typed, never one the server says.
  public let host: String
  /// The host as it is shown and stored, with its port when that is not the usual one.
  public let name: String

  /// From what a person typed; `https://` may be left out, and a path says nothing. Nil when it is no server the app
  /// may ask.
  public init?(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let written = text.contains("://") ? text : "https://" + text
    guard let url = URL(string: written, encodingInvalidCharacters: false), let loadable = PublicURL.loadable(url),
      let host = loadable.host(percentEncoded: true)?.lowercased()
    else { return nil }
    self.host = host
    name = host + (loadable.port.map { $0 == 443 ? "" : ":\($0)" } ?? "")
  }

  var status: URL? { URL(string: "https://\(name)/v1/status") }

  var usage: URL? { URL(string: "https://\(name)/v1/usage") }

  var facts: URL? { URL(string: "https://\(name)/v1/facts") }

  func picture(_ request: MediaServerPicture) -> URL? {
    guard let address = Self.escaped(request.address) else { return nil }
    let (fit, side, strength) = (request.fit.rawValue, request.side, request.strength.rawValue)
    return URL(string: "https://\(name)/v1/picture?url=\(address)&fit=\(fit)&size=\(side)&q=\(strength)")
  }

  func preview(_ page: MediaServerPage) -> URL? {
    Self.escaped(page.address).flatMap { URL(string: "https://\(name)/v1/preview?url=\($0)") }
  }

  private static func escaped(_ address: String) -> String? {
    address.addingPercentEncoding(withAllowedCharacters: unreserved)
  }

  /// Whether the server fetches anything from such an address, so that nobody asks it in vain: not when it is too long,
  /// or names another port than the usual one.
  static func fetches(_ address: String) -> Bool {
    address.utf8.count <= 2_048 && URL(string: address).map { ($0.port ?? 443) == 443 } ?? false
  }

  /// Everything else is escaped, `+` too, which a query reads as a space.
  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

/// How strongly the server makes a picture smaller: the steps it knows, as it writes them.
public enum MediaServerStrength: Int, Hashable, Sendable, Codable, CaseIterable {
  case strongest = 30
  case strong = 45
  case medium = 60
  case light = 75
  case lightest = 85
}

/// A picture the server is asked for.
public struct MediaServerPicture: Hashable, Sendable {
  public enum Fit: String, Hashable, Sendable {
    /// The longer side is `side` at most.
    case inside
    /// The shorter side is `side`, the longer one four times that at most.
    case cover
  }

  /// Where the original is.
  let address: String
  let fit: Fit
  let side: Int
  let strength: MediaServerStrength

  /// Nil when the server fetches nothing from such an address.
  public init?(address: String, fit: Fit, side: Int, strength: MediaServerStrength) {
    guard MediaServerAddress.fetches(address) else { return nil }
    self.address = address
    self.fit = fit
    self.side = side
    self.strength = strength
  }
}

/// A linked page the server is asked to read.
public struct MediaServerPage: Hashable, Sendable {
  /// Without what follows a `#`: a site never gets to see that, and it may be a secret.
  let address: String

  /// Nil when the server fetches nothing from such an address.
  public init?(address: String) {
    // By scalars: with a mark behind it a `#` is another character.
    let address = String(address.unicodeScalars.prefix { $0 != "#" })
    guard MediaServerAddress.fetches(address) else { return nil }
    self.address = address
  }
}

/// A request to the server, with the headers that say who asks. They hold the sign-in: this goes to the server's own
/// host and is not printed.
public struct MediaServerRequest: Sendable {
  public let url: URL
  public let headers: [String: String]
  /// JSON to post; nil: it is a GET.
  public let body: Data?

  init(url: URL, headers: [String: String], body: Data? = nil) {
    self.url = url
    self.headers = headers
    self.body = body
  }

  public static func status(_ server: MediaServerAddress, signedBy headers: [String: String]) -> MediaServerRequest? {
    server.status.map { MediaServerRequest(url: $0, headers: headers) }
  }

  public static func picture(
    _ picture: MediaServerPicture, _ server: MediaServerAddress, signedBy headers: [String: String]
  ) -> MediaServerRequest? {
    server.picture(picture).map {
      MediaServerRequest(url: $0, headers: headers.merging(["Accept": "image/webp"]) { $1 })
    }
  }

  /// `languages`: the user's, the first of which the page's site gets to know from the server.
  public static func preview(
    _ page: MediaServerPage, _ server: MediaServerAddress, languages: [String], signedBy headers: [String: String]
  ) -> MediaServerRequest? {
    let language = languages.first.map { ["Accept-Language": $0] } ?? [:]
    return server.preview(page).map { MediaServerRequest(url: $0, headers: headers.merging(language) { $1 }) }
  }

  public static func usage(_ server: MediaServerAddress, signedBy headers: [String: String]) -> MediaServerRequest? {
    server.usage.map { MediaServerRequest(url: $0, headers: headers) }
  }

  public static func facts(
    of pictures: MediaServerPictures, _ server: MediaServerAddress, signedBy headers: [String: String]
  ) -> MediaServerRequest? {
    server.facts.map { MediaServerRequest(url: $0, headers: headers, body: pictures.question) }
  }
}

extension MediaServerRequest: CustomStringConvertible, CustomReflectable {
  public var description: String { "MediaServerRequest(hidden)" }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}
