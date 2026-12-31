import XCTest

/// Fewer posts of Home for a moment, from the menu in its title (docs/spec.md, "Timelines"), on the synthetic account.
/// No network.
final class NarrowedTimelineUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testHomeShowsOnlyPicturesForAMomentAndStandsWhereItStood() {
    let app = launch(XCUIApplication.inEnglish())
    let read = cell("Synthetic note 38", in: app)
    scroll(app)
    XCTAssertTrue(read.waitForExistence(timeout: 5))
    let place = read.frame.minY
    app.buttons["home.timeline"].tap()
    let pictures = app.buttons["Only pictures and videos"]
    XCTAssertTrue(pictures.waitForExistence(timeout: 5))
    attach("narrow-menu")
    pictures.tap()
    let picture = cell("Synthetic picture", in: app)
    XCTAssertTrue(app.navigationBars["Media"].waitForExistence(timeout: 5))
    XCTAssertTrue(picture.waitForExistence(timeout: 10))
    XCTAssertFalse(cell("Synthetic note", in: app).isHittable)
    sleep(1)
    attach("narrow-pictures")

    // From here to another one, on the same screen, and back by the menu.
    app.buttons["home.timeline"].firstMatch.tap()
    app.buttons["Only reposts"].tap()
    XCTAssertTrue(app.navigationBars["Reposts"].waitForExistence(timeout: 5))
    XCTAssertTrue(cell("A reposted fixture note", in: app).waitForExistence(timeout: 10))
    sleep(1)
    attach("narrow-reposts")
    app.buttons["home.timeline"].firstMatch.tap()
    app.buttons["Everything"].tap()
    XCTAssertTrue(app.buttons["home.accounts"].waitForExistence(timeout: 5))
    sleep(1)
    XCTAssertEqual(read.frame.minY, place, accuracy: 1, "Home moved")
    attach("narrow-home-again")
  }

  @MainActor
  func testTheMenuAndTheListInJapaneseInTheDarkAndWithLargeText() {
    addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    XCUIDevice.shared.appearance = .dark
    for size in ["L", "AccessibilityL"] {
      let app = XCUIApplication.inJapanese()
      app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"]
      _ = launch(app)
      app.buttons["home.timeline"].tap()
      let links = app.buttons["リンクだけ"]
      XCTAssertTrue(links.waitForExistence(timeout: 5))
      attach("narrow-menu-japanese-\(size)")
      links.tap()
      XCTAssertTrue(app.navigationBars["リンク"].waitForExistence(timeout: 5))
      sleep(2)
      attach("narrow-links-japanese-\(size)")
      app.terminate()
    }
  }

  @MainActor
  private func launch(_ app: XCUIApplication) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["row.name"].firstMatch.waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func cell(_ text: String, in app: XCUIApplication) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// A little, and the finger rests before it is lifted.
  @MainActor
  private func scroll(_ app: XCUIApplication) {
    let window = app.windows.firstMatch
    window.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.6)).press(
      forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
  }

  @MainActor
  private func attach(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
