import XCTest

/// The pinned posts of a profile, and what stands for people without a picture (docs/spec.md, "Profile" and "A post in a
/// list"), on the synthetic account: one of its follows pinned two posts, and nobody there has a picture. No network.
final class PinnedPostsUITests: XCTestCase {
  override func setUp() async throws {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testTheNewestPinStandsAboveThePostsAndTheOtherOpens() {
    let app = launch("account")
    openTheProfile(app)
    let pinned = app.descendants(matching: .any)["row.pinned"].firstMatch
    XCTAssertTrue(pinned.waitForExistence(timeout: 10))
    attach(app, "pins-profile")
    let more = app.buttons["row.morePins"].firstMatch
    bring(app, more)
    XCTAssertEqual(more.label, "1 more pinned")
    more.tap()
    XCTAssertTrue(app.navigationBars["Pinned"].waitForExistence(timeout: 5))
    let other = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Synthetic note 14'"))
      .firstMatch
    XCTAssertTrue(other.waitForExistence(timeout: 5))
    attach(app, "pins-others")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(more.waitForExistence(timeout: 5))
  }

  @MainActor
  func testPinsAndPlanetsInTheDarkWithLargeText() {
    let app = launch("account", size: "UICTContentSizeCategoryAccessibilityXL", appearance: .dark)
    attach(app, "planets-home-dark-large")
    openTheProfile(app)
    bring(app, app.descendants(matching: .any)["row.pinned"].firstMatch)
    attach(app, "pins-profile-dark-large")
    let more = app.buttons["row.morePins"].firstMatch
    bring(app, more)
    attach(app, "pins-more-dark-large")
    more.tap()
    XCTAssertTrue(app.navigationBars["Pinned"].waitForExistence(timeout: 5))
    attach(app, "pins-others-dark-large")
  }

  /// The planets in the account menu, and the licences of what draws them, in the settings.
  @MainActor
  func testTheAccountMenuShowsPlanetsAndTheSettingsHaveTheLicences() {
    let app = launch("account-two")
    app.buttons["home.accounts"].tap()
    XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 5))
    attach(app, "planets-menu")
    app.buttons["home.settings"].tap()
    XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
    app.openSettings("licences")
    let stellarid = app.buttons["licences.stellarid"]
    XCTAssertTrue(stellarid.waitForExistence(timeout: 5))
    attach(app, "licences")
    stellarid.tap()
    XCTAssertTrue(
      app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'MIT License'")).firstMatch
        .waitForExistence(timeout: 5))
    attach(app, "licences-stellarid")
  }

  @MainActor
  private func launch(
    _ fixture: String, size: String? = nil, appearance: XCUIDevice.Appearance = .light
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(app.buttons["row.name"].firstMatch.waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func openTheProfile(_ app: XCUIApplication) {
    let name = app.buttons.matching(identifier: "row.name")
      .matching(NSPredicate(format: "label CONTAINS 'Example Author 4'")).firstMatch
    bring(app, name)
    if app.launchArguments.contains("UICTContentSizeCategoryAccessibilityXL") == false { attach(app, "planets-home") }
    name.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
  }

  /// Scrolls up until the element is between the bars.
  @MainActor
  private func bring(_ app: XCUIApplication, _ element: XCUIElement) {
    let bottom = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY : app.frame.maxY
    for _ in 0..<12 where !(element.exists && element.isHittable && element.frame.maxY < bottom - 4) {
      app.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(element.exists && element.isHittable, "not on screen: \(element)")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
