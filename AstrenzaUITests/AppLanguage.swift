import XCTest

extension XCUIApplication {
  /// The app in English, whatever the simulator speaks: the tests find buttons and texts by their English words.
  static func inEnglish() -> XCUIApplication { speaking("en", region: "en_US") }

  static func inJapanese() -> XCUIApplication { speaking("ja", region: "ja_JP") }

  private static func speaking(_ language: String, region: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", region]
    return app
  }
}
