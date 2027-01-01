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

  /// A choice shows on the page and is taken back at its end.
  @MainActor
  func testWhatIsChosenIsKeptAndTakenBack() {
    let app = launch()
    app.openSettings("farSide")
    app.pick("The orbit opens", of: "farSide.opening")
    app.pick("Race with light", of: "farSide.show")
    let stands = app.sliders["farSide.stands"]
    // Drawn from its thumb to the very end, which `adjust` only comes near.
    stands.coordinate(withNormalizedOffset: CGVector(dx: 0.8 / 3, dy: 0.5)).press(
      forDuration: 0.1, thenDragTo: stands.coordinate(withNormalizedOffset: CGVector(dx: -0.08, dy: 0.5)))
    XCTAssertEqual(stands.value as? String, "0.0 s")
    XCTAssertFalse(app.buttons["farSide.play"].isEnabled, "there is a start that takes no time")
    app.pick("Always", of: "farSide.often")
    let heart = app.buttons["settings.farSide.heart"]
    scroll(to: heart, in: app)
    heart.tap()
    let choice = app.buttons["farSide.look.heart-moon"]
    XCTAssertTrue(choice.waitForExistence(timeout: 5))
    choice.tap()
    XCTAssertTrue(choice.isSelected)
    film("heart", 12, every: 50_000)
    back(app)
    XCTAssertTrue(heart.waitForExistence(timeout: 5))
    XCTAssertTrue(heart.label.contains("Once around"), heart.label)
    app.pick("Full moon", of: "farSide.day")
    attach(app, "chosen")
    let putBack = app.buttons["farSide.putBack"]
    scroll(to: putBack, in: app)
    putBack.tap()
    XCTAssertTrue(putBack.wait(for: \.isEnabled, toEqual: false, timeout: 5))
    XCTAssertTrue(app.buttons["farSide.day"].label.contains("Today"), app.buttons["farSide.day"].label)
    scroll(to: heart, in: app, down: true)
    XCTAssertTrue(heart.label.contains("By chance"), heart.label)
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
