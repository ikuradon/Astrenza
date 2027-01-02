import Foundation

/// What whoever built the app set up for push (docs/decisions/0020-push-servers.md): the bridge that hands on to Apple,
/// and a push server to suggest. No address of either is in the app's code.
public struct PushBuild: Hashable, Sendable {
  public let bridge: PushOrigin
  public let suggested: PushOrigin?
  /// Whoever runs the suggested server runs the bridge too.
  public let hasOneOperator: Bool
  public let environment: PushEnvironment

  public init(bridge: PushOrigin, suggested: PushOrigin?, hasOneOperator: Bool, environment: PushEnvironment) {
    self.bridge = bridge
    self.suggested = suggested
    self.hasOneOperator = hasOneOperator
    self.environment = environment
  }

  /// `setting`: a value of the app's Info.plist. `environment`: as the signature says. Nil when this build cannot
  /// receive push.
  public init?(environment: PushEnvironment?, _ setting: (String) -> String?) {
    guard setting("AstrenzaPush") == "YES", let bridge = setting("AstrenzaPushBridge").flatMap(PushOrigin.init),
      let environment
    else { return nil }
    self.init(
      bridge: bridge, suggested: setting("AstrenzaPushGateway").flatMap(PushOrigin.init),
      hasOneOperator: setting("AstrenzaPushOneOperator") == "YES", environment: environment)
  }
}

/// Which of Apple's two push services knows this installation.
public enum PushEnvironment: String, Hashable, Sendable, Codable {
  case production
  case sandbox

  /// By the provisioning profile inside the app (`embedded.mobileprovision`), since a Release build on the developer's
  /// own iPhone is of the sandbox too. Nil for a profile without push.
  public init?(profile: Data) {
    // A signed envelope around a property list, which stands in it as it is.
    guard let start = profile.firstRange(of: Data("<?xml".utf8)),
      let end = profile.firstRange(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
      let list = try? PropertyListSerialization.propertyList(
        from: profile.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
      let entitlements = list["Entitlements"] as? [String: Any]
    else { return nil }
    switch entitlements["aps-environment"] as? String {
    case "development": self = .sandbox
    case "production": self = .production
    default: return nil
    }
  }
}
