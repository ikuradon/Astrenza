import XCTest

/// The start of the app (docs/spec.md, "The start"). The fixture account has a start screen only where the arguments name
/// one. No network.
final class LaunchCoverUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// It gives way to Home, which says what it waits for until the posts are there.
  @MainActor
  func testASlowStartSaysWhatItWaitsForUntilThePostsAreThere() {
    openSlowly(.light, "light")
    openSlowly(.dark, "dark-large", size: "UICTContentSizeCategoryAccessibilityXXXL")
  }

  /// Without the tap it would stand for as long as it can.
  @MainActor
  func testATapEndsAStartScreen() {
    let app = launch("account", ["-AstrenzaLaunchShow", "sunrise", "-AstrenzaLaunchStands", "3"])
    let began = Date()
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.descendants(matching: .any)["launch.cover"].waitForNonExistence(timeout: 2))
    XCTAssertTrue(app.buttons["home.compose"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.compose"].isHittable)
    // The tap opened nothing under it.
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 5))
    XCTContext.runActivity(named: "gone \(Date().timeIntervalSince(began)) s after the launch") { _ in }
  }

  @MainActor
  private func launch(_ fixture: String, _ arguments: [String]) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture] + arguments
    app.launch()
    return app
  }

  @MainActor
  private func openSlowly(_ appearance: XCUIDevice.Appearance, _ name: String, size: String? = nil) {
    XCUIDevice.shared.appearance = appearance
    let app = launch("account-slow", size.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
    attach(app, "launch-cover-\(name)")
    XCTAssertTrue(app.descendants(matching: .any)["home.opening"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any)["launch.cover"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.compose"].isHittable)
    XCTAssertTrue(app.staticTexts["Opening your posts"].waitForExistence(timeout: 5))
    attach(app, "launch-home-\(name)")
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any)["home.opening"].waitForNonExistence(timeout: 5))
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
