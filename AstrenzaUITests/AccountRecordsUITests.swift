import XCTest

/// The editors of the account's profile and relays (docs/spec.md, "Profile and relays") on the fixture account whose key
/// is on the device and which has neither yet; one of the relays refuses its posts. No network; example hosts only.
final class AccountRecordsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-relays"]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  /// What was typed shows on the profile; an address the app does not take says why, and leaves the sheet open.
  @MainActor
  func testTheProfileIsEdited() {
    let app = launch()
    app.tabBars.buttons["Profile"].tap()
    let edit = app.buttons["profile.edit"]
    XCTAssertTrue(edit.waitForExistence(timeout: 5))
    attach(app, "profile-before")
    edit.tap()
    let name = app.textFields["editor.name"]
    let save = app.buttons["editor.save"]
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    XCTAssertFalse(save.isEnabled)
    attach(app, "editor")
    name.tap()
    name.typeText("Edited Name")
    let picture = app.textFields["editor.picture"]
    picture.tap()
    picture.typeText("http://example.com/me.png")
    save.tap()
    let problem = app.descendants(matching: .any)["editor.picture.problem"]
    XCTAssertTrue(problem.waitForExistence(timeout: 5))
    XCTAssertTrue(problem.label.contains("https://"), problem.label)
    attach(app, "editor-problem")
    picture.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 25))
    save.tap()
    XCTAssertTrue(name.waitForNonExistence(timeout: 5))
    let header = app.descendants(matching: .any)["profile.header"]
    XCTAssertTrue(header.staticTexts["Edited Name"].waitForExistence(timeout: 5))
    attach(app, "profile-after")
  }

  /// The first list, then a change of it, which a suggestion makes, as they show after leaving the screen.
  @MainActor
  func testTheRelaysAreEdited() {
    let app = launch()
    openRelays(app)
    let field = app.textFields["relays.new"]
    let save = app.buttons["relays.save"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertFalse(save.isEnabled)
    attach(app, "relays-none")
    for relay in ["wss://relay.example.com", "wss://relay.example.org"] {
      field.tap()
      field.typeText("\(relay)\n")
      XCTAssertTrue(app.staticTexts[relay].waitForExistence(timeout: 5))
    }
    // Closing the settings, here by pulling the sheet down, loses nothing that is not saved yet.
    let bar = app.navigationBars["Your relays"]
    bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
    XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
    openRelays(app)
    XCTAssertTrue(app.staticTexts["wss://relay.example.org"].waitForExistence(timeout: 5))
    save.tap()
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 10))
    attach(app, "relays-saved")

    let stop = app.buttons["Stop writing there"]
    show(stop, in: app)
    attach(app, "relays-advice")
    stop.tap()
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 5), "the suggestion changes only the list")
    XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
    save.tap()
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 10))
    app.backToSettings()
    openRelays(app)
    let uses = app.buttons.matching(identifier: "relays.use")
    XCTAssertTrue(uses.element(boundBy: 1).waitForExistence(timeout: 5))
    XCTAssertEqual(uses.allElementsBoundByIndex.map { $0.value as? String }, ["Read and write", "Read only"])
  }

  /// Scrolls the form up until the element is wholly on the screen.
  @MainActor
  private func show(_ element: XCUIElement, in app: XCUIApplication) {
    let screen = app.windows.firstMatch.frame
    for _ in 0..<12 {
      if element.waitForExistence(timeout: 1), element.isHittable, element.frame.maxY < screen.maxY - 40 { return }
      app.swipeUp(velocity: .slow)
    }
    XCTFail("\(element) never showed")
  }

  @MainActor
  private func openRelays(_ app: XCUIApplication) {
    app.openSettings("ownRelays")
    XCTAssertTrue(app.navigationBars["Your relays"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
