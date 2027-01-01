import XCTest

/// What is chosen for the whole app (docs/spec.md, "Display" and "Links"), on the synthetic accounts. No network.
final class ChoicesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(_ fixture: String, first: String) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    app.launch()
    XCTAssertTrue(row(app, first).waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// The posts of Home take a choice over under the sheet, and the one that was being read stands where it stood: with
  /// rows that get lower, and with rows that grow.
  @MainActor
  func testDisplayChangesThePostsAndKeepsTheOneBeingRead() {
    let texts = [
      "Rows: a new post.", "Rows: a post by somebody with long names.", "Rows: a post by nobody known.",
      "Rows: a post without zaps.",
    ]
    let app = launch("account-writer-rows", first: "Rows: a new post.")
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -190)), withVelocity: .slow,
      thenHoldForDuration: 0.3)
    // The first one of which more than half shows is the one being read.
    let bar = app.navigationBars.firstMatch.frame.maxY
    let read = texts.map { row(app, $0) }.first { $0.exists && $0.frame.midY > bar } ?? row(app, texts[2])
    XCTAssertTrue(read.waitForExistence(timeout: 5))
    let before = read.frame

    app.openSettings("display")
    app.pick("Compact", of: "settings.density")
    attach(app, "display-compact")
    app.closeSettings()
    let compact = read.frame
    XCTAssertLessThan(compact.height, before.height - 5)
    XCTAssertEqual(compact.minY, before.minY, accuracy: 1)
    attach(app, "display-compact-home")

    app.openSettings("display")
    app.turn("settings.followsTextSize")
    let slider = app.sliders["settings.textSize"]
    XCTAssertTrue(slider.waitForExistence(timeout: 5))
    slider.adjust(toNormalizedSliderPosition: 0.7)
    app.closeSettings()
    XCTAssertGreaterThan(read.frame.height, compact.height + 10)
    XCTAssertEqual(read.frame.minY, before.minY, accuracy: 1)
    attach(app, "display-large-home")
  }

  /// "Custom" comes with the keyboard, and the line under the address says at every letter what opens.
  @MainActor
  func testPostsOpenOnASiteOfOnesOwn() {
    let app = launch("account-writer", first: "Synthetic note 39")
    app.openSettings("links")
    app.pick("Custom", of: "settings.postPages")
    let address = app.textFields["settings.postPages.address"]
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Until then njump.me opens."].exists)
    app.typeText("pages")
    let problem = "Enter a whole address that starts with https://. Until then njump.me opens."
    XCTAssertTrue(app.staticTexts[problem].waitForExistence(timeout: 5))
    app.typeText(".example.com/%s")
    XCTAssertTrue(app.staticTexts["Opens https://pages.example.com/nevent1…"].waitForExistence(timeout: 5))
    attach(app, "links-custom")
    app.backToSettings()
    app.openSettings("links")
    XCTAssertEqual(address.value as? String, "pages.example.com/%s")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
