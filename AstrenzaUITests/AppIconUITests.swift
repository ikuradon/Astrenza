import XCTest

/// "App icon" in the settings (docs/spec.md, "Icon and colour") on the synthetic account. No network.
final class AppIconUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testATapChangesTheIconAndTheAppsOwnComesBack() {
    let app = launch()
    let own = app.buttons["appIcon.AppIcon"]
    if !own.isSelected { choose(own, in: app) }
    attach(app, "app-icon")
    let comet = app.buttons["appIcon.Comet"]
    choose(comet, in: app)
    XCTAssertFalse(own.isSelected)
    attach(app, "app-icon-comet")
    // iOS keeps the choice, and the page finds it there.
    app.terminate()
    open(app)
    XCTAssertTrue(comet.isSelected)
    choose(own, in: app)
    XCTAssertFalse(comet.isSelected)
  }

  @MainActor
  func testTheIconsAreSeenInTheDarkAndAtAnAccessibilitySize() {
    XCUIDevice.shared.appearance = .dark
    attach(launch(), "app-icon-dark")
    attach(launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]), "app-icon-large")
  }

  @MainActor
  private func choose(_ icon: XCUIElement, in app: XCUIApplication) {
    icon.tap()
    // What iOS says about it, in an alert of its own.
    let own = app.alerts.firstMatch
    let systems = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    let isTold = NSPredicate { _, _ in own.exists || systems.exists }
    XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: isTold, evaluatedWith: nil)], timeout: 10), .completed)
    attach(app, "app-icon-alert")
    let alert = own.exists ? own : systems
    alert.buttons.firstMatch.tap()
    XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
    XCTAssertTrue(icon.isSelected)
  }

  @MainActor
  private func launch(_ arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"] + arguments
    open(app)
    return app
  }

  /// Starts the app and goes to the page, which is far down in the settings.
  @MainActor
  private func open(_ app: XCUIApplication) {
    app.launch()
    app.openSettings()
    let link = app.buttons["settings.appIcon"]
    for _ in 0..<20 where !link.isHittable { app.swipeUp(velocity: .slow) }
    link.tap()
    XCTAssertTrue(app.navigationBars["App icon"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
