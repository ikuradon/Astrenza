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
    open(.light, "light")
    open(.dark, "dark-large", size: "UICTContentSizeCategoryAccessibilityXXXL")
  }

  @MainActor
  private func open(_ appearance: XCUIDevice.Appearance, _ name: String, size: String? = nil) {
    XCUIDevice.shared.appearance = appearance
    let app = XCUIApplication()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-slow"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    attach(app, "launch-cover-\(name)")
    XCTAssertTrue(app.descendants(matching: .any)["home.opening"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any)["launch.cover"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.compose"].isHittable)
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
