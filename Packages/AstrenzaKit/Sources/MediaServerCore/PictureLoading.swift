/// What the user set for the preview server, kept per account beside its other settings. What signs in is not in here
/// (`MediaServerSignIn`).
public struct MediaServerSettings: Hashable, Sendable, Codable {
  /// The server's address, as `MediaServerAddress.name` writes it; nil: there is none.
  public var server: String?
  public var strengthOnWiFi = MediaServerStrength.light
  public var strengthOnMobileData = MediaServerStrength.strong
  /// "When the server fails, load from the original site": by itself on Wi-Fi only, elsewhere on a tap.
  public var asksSite = true

  /// The name of the group in the account's settings.
  public static let storeName = "media-server"

  public init() {}

  /// What is missing or cannot be read is as it was never set.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = MediaServerSettings()
    server = try? values.decode(String.self, forKey: .server)
    strengthOnWiFi =
      (try? values.decode(MediaServerStrength.self, forKey: .strengthOnWiFi)) ?? defaults.strengthOnWiFi
    strengthOnMobileData =
      (try? values.decode(MediaServerStrength.self, forKey: .strengthOnMobileData)) ?? defaults.strengthOnMobileData
    asksSite = (try? values.decode(Bool.self, forKey: .asksSite)) ?? defaults.asksSite
  }
}

/// What the network means for pictures.
public enum PictureNetwork: Hashable, Sendable {
  case wifi
  case mobileData
  /// Low Data Mode: nothing loads without a tap.
  case lowData

  /// `mobileData`: mobile data mode is on, by the user's setting and the path. Off by hand, Low Data Mode does not
  /// count either: the user said so.
  public init(mobileData: Bool, isConstrained: Bool) {
    self = !mobileData ? .wifi : isConstrained ? .lowData : .mobileData
  }
}

/// How a picture that is not on the device loads, or what a linked page says of itself: where it is asked for, one place
/// after the other, and whether that waits for a tap. The one place that decides it.
public struct PictureLoading: Hashable, Sendable {
  public enum Source: Hashable, Sendable {
    case server(MediaServerStrength)
    /// The host of the picture's or the page's own address, which then sees this phone.
    case site
  }

  /// Without a tap; empty: it waits for one.
  public let byItself: [Source]
  public let onTap: [Source]

  public var waitsForTap: Bool { byItself.isEmpty }

  public init(network: PictureNetwork, settings: MediaServerSettings, state: MediaServerState) {
    guard settings.server != nil else {
      (byItself, onTap) = (network == .wifi ? [.site] : [], [.site])
      return
    }
    let server = Source.server(network == .wifi ? settings.strengthOnWiFi : settings.strengthOnMobileData)
    onTap = settings.asksSite ? [server, .site] : [server]
    byItself =
      switch (network, state) {
      case (.wifi, _): onTap
      // Nothing would come, so the boxes offer their load at once.
      case (.mobileData, .refuses), (.lowData, _): []
      case (.mobileData, _): [server]
      }
  }
}
