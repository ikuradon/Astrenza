import Foundation
import SyncCore

/// The user's picture server, "Picture server" in the settings: it hands over small copies of pictures from anywhere
/// (docs/spec.md, "Picture server"). An `https` address on a public host. Not where the user's own pictures are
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

  func picture(_ request: MediaServerPicture) -> URL? {
    guard let address = request.address.addingPercentEncoding(withAllowedCharacters: Self.unreserved) else {
      return nil
    }
    let (fit, side, strength) = (request.fit.rawValue, request.side, request.strength.rawValue)
    return URL(string: "https://\(name)/v1/picture?url=\(address)&fit=\(fit)&size=\(side)&q=\(strength)")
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

  /// The server reads no longer address.
  static let maximumAddress = 2_048

  /// Nil when the server fetches nothing from such an address, so that nobody asks it: it is too long, or names another
  /// port than the usual one.
  public init?(address: String, fit: Fit, side: Int, strength: MediaServerStrength) {
    guard address.utf8.count <= Self.maximumAddress, let url = URL(string: address), (url.port ?? 443) == 443
    else { return nil }
    self.address = address
    self.fit = fit
    self.side = side
    self.strength = strength
  }
}

/// A request to the server, with the headers that say who asks. They hold the sign-in: this goes to the server's own
/// host and is not printed.
public struct MediaServerRequest: Sendable {
  public let url: URL
  public let headers: [String: String]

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
}

extension MediaServerRequest: CustomStringConvertible, CustomReflectable {
  public var description: String { "MediaServerRequest(hidden)" }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}
