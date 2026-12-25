import XCTest

/// Posts whose pictures never load (docs/spec.md, "A post in a list"): their boxes show what the post says of them, on
/// Wi-Fi and, under the button that loads them, on mobile data. No network.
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
    XCTAssertFalse(wifi.buttons["Load"].exists)
    _ = launch("account-pictures", "placeholders-dark", .dark)
    let mobile = launch("account-pictures-mobile", "placeholders-mobile", .light)
    XCTAssertTrue(mobile.buttons["Load"].firstMatch.exists)
    _ = launch(
      "account-pictures-mobile", "placeholders-mobile-dark-large", .dark, "UICTContentSizeCategoryAccessibilityXL")
  }

  /// Opens Home at its newest posts and goes on to the ones below, a screenshot of each.
  @MainActor
  private func launch(
    _ fixture: String, _ name: String, _ appearance: XCUIDevice.Appearance, _ size: String? = nil
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = XCUIApplication.inEnglish()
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
