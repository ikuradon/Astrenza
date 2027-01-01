import XCTest

/// Posts whose pictures never load (docs/spec.md, "A post in a list" and "While something loads"): their boxes show what
/// the post says of them, on Wi-Fi with the planet and on mobile data under the button that loads them. No network.
final class PicturePlaceholdersUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testBoxesShowABlurredPictureUntilTheirsIsThere() {
    let wifi = launch("account-pictures", "placeholders", .light)
    XCTAssertTrue(wifi.buttons["Load"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(isComing(wifi, "Loading"))
    let japanese = launch("account-pictures", "placeholders-dark-ja", .dark, in: .inJapanese())
    XCTAssertTrue(isComing(japanese, "読み込み中"))
    let mobile = launch("account-pictures-mobile", "placeholders-mobile", .light)
    XCTAssertTrue(mobile.buttons["Load"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(isComing(mobile, "Loading"))
    _ = launch(
      "account-pictures-mobile", "placeholders-mobile-dark-large", .dark, "UICTContentSizeCategoryAccessibilityXL")
  }

  /// Whether VoiceOver says of a picture that it is on its way.
  @MainActor
  private func isComing(_ app: XCUIApplication, _ value: String) -> Bool {
    app.buttons.matching(NSPredicate(format: "identifier == 'row.media' AND value == %@", value)).firstMatch.exists
  }

  /// Opens Home at its newest posts and goes on to the ones below, a screenshot of each.
  @MainActor
  private func launch(
    _ fixture: String, _ name: String, _ appearance: XCUIDevice.Appearance, _ size: String? = nil,
    in app: XCUIApplication = .inEnglish()
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(app.buttons["row.media"].firstMatch.waitForExistence(timeout: 10))
    for part in 1...3 {
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = "\(name)-\(part)"
      attachment.lifetime = .keepAlways
      add(attachment)
      if part < 3 { app.swipeUp(velocity: .slow) }
    }
    return app
  }
}
