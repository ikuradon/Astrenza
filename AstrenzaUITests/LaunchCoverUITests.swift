import XCTest

/// A start that takes long (docs/spec.md, "Home"): the cover shows the planet, then what it waits for, and gives way to
/// Home, which says the same until the posts are there. No network.
final class LaunchCoverUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testASlowStartSaysWhatItWaitsForUntilThePostsAreThere() {
    open(.inEnglish(), .light, "light", says: "Opening your posts")
    open(
      .inEnglish(), .dark, "dark-large", size: "UICTContentSizeCategoryAccessibilityXXXL", says: "Opening your posts")
  }

  @MainActor
  func testASlowStartSpeaksJapanese() {
    open(.inJapanese(), .light, "ja", says: "投稿を読み込んでいます")
  }

  @MainActor
  private func open(
    _ app: XCUIApplication, _ appearance: XCUIDevice.Appearance, _ name: String, size: String? = nil, says words: String
  ) {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", "account-slow"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    attach(app, "launch-cover-\(name)")
    XCTAssertTrue(app.descendants(matching: .any)["home.opening"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any)["launch.cover"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.compose"].isHittable)
    XCTAssertTrue(app.staticTexts[words].exists)
    attach(app, "launch-home-\(name)")
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 15))
    XCTAssertFalse(app.descendants(matching: .any)["home.opening"].exists)
    attach(app, "launch-posts-\(name)")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
