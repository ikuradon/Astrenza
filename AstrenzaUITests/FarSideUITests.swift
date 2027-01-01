import XCTest

/// "The far side of the moon" (docs/spec.md) on the synthetic account: the way to it, every page of it in screenshots to
/// look at, and what is chosen there. No network.
final class FarSideUITests: XCTestCase {
  private static let large = "UICTContentSizeCategoryAccessibilityXL"

  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// The moon goes a quarter round at each tap and says where it is; at the seventh the page opens. From then on it has
  /// a row, until it is hidden again.
  @MainActor
  func testSevenTapsOnThePlanetLeadToIt() {
    let app = launch(page: nil)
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
  private func walk(_ app: XCUIApplication, _ look: String) {
    app.openSettings("farSide")
    attach(app, "\(look)-page")
    for part in 1...3 {
      app.swipeUp()
      attach(app, "\(look)-page-\(part)")
    }
    app.backToSettings()
    let pages = ["farSide.loading", "farSide.pull", "farSide.heart", "farSide.repost", "farSideFound", "farSideStarts"]
    app.walkSettings(pages) { page in
      film("\(look)-\(page.replacing(".", with: "-"))", page.hasPrefix("farSide.") ? 3 : 1, every: 400_000)
      for part in 1...(page == "farSideFound" ? 3 : 1) {
        app.swipeUp()
        attach(app, "\(look)-\(page.replacing(".", with: "-"))-below-\(part)")
      }
    }
  }

  /// `page`: "known", as if it was found long ago, or "all", as if every surprise was seen too.
  @MainActor
  private func launch(
    _ app: XCUIApplication = .inEnglish(), page: String? = "known", _ appearance: XCUIDevice.Appearance = .light,
    _ arguments: [String] = []
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", "account"] + arguments
    if let page { app.launchArguments += ["-AstrenzaFarSide", page] }
    app.launch()
    return app
  }

  @MainActor
  private func back(_ app: XCUIApplication) { app.navigationBars.buttons.firstMatch.tap() }

  @MainActor
  private func scroll(to element: XCUIElement, in app: XCUIApplication, down: Bool = false) {
    for _ in 0..<8 where !element.exists || !element.isHittable {
      if down { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
    }
    XCTAssertTrue(element.exists && element.isHittable, "\(element)")
  }

  @MainActor
  private func film(_ name: String, _ count: Int, every pause: UInt32 = 300_000) {
    for part in 1...count {
      attach(XCUIScreen.main.screenshot(), "\(name)-\(part)")
      usleep(pause)
    }
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) { attach(app.screenshot(), name) }

  private func attach(_ screenshot: XCUIScreenshot, _ name: String) {
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = "far-side-\(name)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
