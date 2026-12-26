import AstrenzaCore
import Foundation

/// Static, non-UI facts about the app. Kept separate from views so they can be unit tested.
enum AppMetadata {
  static let displayName = "Astrenza"

  /// The version, with the number of the build.
  static var version: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? ""
    return "\(version) (\(info?["CFBundleVersion"] as? String ?? ""))"
  }

  /// Where the source is.
  static let source = URL(string: "https://github.com/ikuradon/Astrenza") ?? URL(filePath: "/")

  /// Version of the shared `AstrenzaCore` module the app is linked against.
  static var coreVersion: String { AstrenzaCore.version }
}
