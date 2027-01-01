import XCTest

/// The way to "The far side of the moon" (docs/spec.md) and back, on the synthetic account. No network.
final class FarSideUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// The moon goes a quarter round at each tap and says where it is; at the seventh the page opens. From then on it has
  /// a row, until it is hidden again.
  @MainActor
  func testSevenTapsOnThePlanetLeadToIt() {
    let app = launch()
    app.openSettings("about")
    let (planet, hint, row) = (
      app.buttons["about.planet"], app.staticTexts["about.hint"], app.buttons["settings.farSide"]
    )
    XCTAssertTrue(planet.waitForExistence(timeout: 5))
    XCTAssertTrue(hint.waitForExistence(timeout: 5))
    XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    attach(app, "about")
    XCTAssertEqual(planet.value as? String, "The moon is on the left")
    planet.tap()
    XCTAssertEqual(planet.value as? String, "The moon is in front")
    for _ in 2...6 { planet.tap() }
    XCTAssertEqual(planet.value as? String, "The moon is on the right")
    attach(app, "about-six")
    planet.tap()
    let play = app.buttons["farSide.play"]
    XCTAssertTrue(play.waitForExistence(timeout: 5), "seven taps lead nowhere")
    attach(app, "opened")

    back(app)
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertTrue(hint.waitForNonExistence(timeout: 5))
    XCTAssertEqual(planet.value as? String, "The moon is on the far side")
    attach(app, "about-known")
    row.tap()
    let hide = app.buttons["farSide.hide"]
    scroll(to: hide, in: app)
    attach(app, "end")
    hide.tap()
    XCTAssertTrue(hint.waitForExistence(timeout: 5), "it does not lead back")
    XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    XCTAssertEqual(planet.value as? String, "The moon is on the left")
  }

  // MARK: -

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    app.launch()
    return app
  }

  @MainActor
  private func back(_ app: XCUIApplication) { app.navigationBars.buttons.firstMatch.tap() }

  @MainActor
  private func scroll(to element: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<8 where !element.exists || !element.isHittable { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(element.exists && element.isHittable, "\(element)")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "far-side-\(name)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
