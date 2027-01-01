import Foundation

/// Static, non-UI facts about the app. Kept separate from views so they can be unit tested.
enum AppMetadata {
  static let displayName = "Astrenza"

  /// The app's name as iOS says it, on the Home Screen and in the Settings app: a Debug build has another one.
  static var nameOnThePhone: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? displayName
  }

  /// The version, with the number of the build.
  static var version: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? ""
    return "\(version) (\(info?["CFBundleVersion"] as? String ?? ""))"
  }

  /// Where the source is.
  static let source = URL(string: "https://github.com/ikuradon/Astrenza") ?? URL(filePath: "/")
}
