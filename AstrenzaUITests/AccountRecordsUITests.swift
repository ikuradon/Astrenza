import XCTest

/// The editors of the account's profile and relays (docs/spec.md, "Profile and relays") on the fixture account whose key
/// is on the device and which has neither yet. No network; example hosts only.
final class AccountRecordsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(_ fixture: String = "account-writer") -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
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

  /// The first list, then a change of it, as they show after leaving the screen.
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

    app.buttons["relays.remove"].firstMatch.tap()
    XCTAssertFalse(app.staticTexts["wss://relay.example.com"].exists)
    app.buttons["relays.use"].firstMatch.tap()
    app.buttons["Read only"].tap()
    let problem = app.descendants(matching: .any)["relays.problem"]
    XCTAssertTrue(problem.waitForExistence(timeout: 5))
    XCTAssertFalse(save.isEnabled)
    attach(app, "relays-problem")
    app.buttons["relays.use"].firstMatch.tap()
    app.buttons["Read and write"].tap()
    save.tap()
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 10))
    bar.buttons.firstMatch.tap()
    openRelays(app)
    XCTAssertTrue(app.staticTexts["wss://relay.example.org"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["wss://relay.example.com"].exists)
  }

  @MainActor
  func testAReadOnlyAccountIsToldWhatItNeeds() {
    let app = launch("account")
    app.tabBars.buttons["Profile"].tap()
    XCTAssertTrue(app.buttons["profile.edit"].waitForExistence(timeout: 5))
    app.buttons["profile.edit"].tap()
    let alert = app.alerts["Read-only account"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.buttons["Open Settings"].tap()
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    openRelays(app)
    XCTAssertTrue(app.descendants(matching: .any)["relays.readOnly"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.textFields["relays.new"].exists)
  }

  @MainActor
  private func openRelays(_ app: XCUIApplication) {
    if !app.navigationBars["Settings"].exists { app.openSettings() }
    let link = app.buttons["settings.ownRelays"]
    XCTAssertTrue(link.waitForExistence(timeout: 5))
    link.tap()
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
