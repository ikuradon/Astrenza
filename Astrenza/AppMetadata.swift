import AstrenzaCore

/// Static, non-UI facts about the app. Kept separate from views so they can be unit tested.
enum AppMetadata {
  static let displayName = "Astrenza"

  /// Version of the shared `AstrenzaCore` module the app is linked against.
  static var coreVersion: String { AstrenzaCore.version }
}
