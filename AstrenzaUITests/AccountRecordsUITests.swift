import XCTest

/// The editors of the account's profile and relays (docs/spec.md, "Profile and relays") on the fixture account whose key
/// is on the device and which has neither yet. No network; example hosts only.
final class AccountRecordsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(
    _ fixture: String = "account-writer", as app: XCUIApplication = .inEnglish(), _ more: [String] = []
  ) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", fixture] + more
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
    XCTAssertTrue(app.staticTexts["wss://relay.example.com"].waitForNonExistence(timeout: 5))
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
    app.backToSettings()
    openRelays(app)
    XCTAssertTrue(app.staticTexts["wss://relay.example.org"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["wss://relay.example.com"].waitForNonExistence(timeout: 5))
  }

  /// A suggestion's button changes the list and nothing else, one that was put away does not come back, and what is
  /// suggested follows the list as it is edited.
  @MainActor
  func testSuggestionsChangeTheListBeforeItIsSaved() {
    let app = launch("account-writer-relays")
    openRelays(app)
    let advice = app.staticTexts.matching(identifier: "relays.advice")
    let save = app.buttons["relays.save"]
    show(advice.element(boundBy: 2), in: app)
    XCTAssertEqual(advice.count, 3)
    XCTAssertTrue(
      advice.element(boundBy: 0).label.hasPrefix("relay.example.net did not answer on the last 12 days it was tried"))
    XCTAssertTrue(advice.element(boundBy: 1).label.contains("refused your last 5 posts. It said: “restricted: members"))
    XCTAssertTrue(advice.element(boundBy: 2).label.hasPrefix("You write to 6 relays."))
    attach(app, "relay-advice")
    app.buttons["Stop writing there"].tap()
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    XCTAssertEqual(advice.count, 2)
    app.buttons["relays.advice.take"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["wss://relay.example.net"].waitForNonExistence(timeout: 5))
    XCTAssertEqual(advice.count, 0, "four are left to write to")
    save.tap()
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 10))

    // One relay alone is no list either.
    for _ in 0..<4 { app.buttons.matching(identifier: "relays.remove").element(boundBy: 1).tap() }
    show(advice.firstMatch, in: app)
    XCTAssertTrue(advice.firstMatch.label.contains("41 of the people you follow write to busy.example.com."))
    attach(app, "relay-advice-alone")
    app.buttons["relays.advice.putAway"].tap()
    XCTAssertTrue(advice.firstMatch.waitForNonExistence(timeout: 5))
    app.backToSettings()
    openRelays(app)
    XCTAssertTrue(app.staticTexts["wss://relay.example.com"].waitForExistence(timeout: 5))
    XCTAssertFalse(advice.firstMatch.waitForExistence(timeout: 2))
  }

  @MainActor
  func testSuggestionsAtAnAccessibilitySizeAndInJapaneseInTheDark() {
    addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    let large = launch(
      "account-writer-relays", as: .inEnglish(),
      ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
    openRelays(large)
    show(large.buttons["relays.advice.putAway"].firstMatch, in: large)
    attach(large, "relay-advice-large")
    large.terminate()
    XCUIDevice.shared.appearance = .dark
    let app = launch("account-writer-relays", as: .inJapanese())
    app.openSettings("ownRelays")
    show(app.staticTexts.matching(identifier: "relays.advice").element(boundBy: 2), in: app)
    attach(app, "relay-advice-dark-japanese")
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
  func testAReadOnlyAccountIsToldWhatItNeeds() {
    let app = launch("account")
    app.tabBars.buttons["Profile"].tap()
    XCTAssertTrue(app.buttons["profile.edit"].waitForExistence(timeout: 5))
    app.buttons["profile.edit"].tap()
    let alert = app.alerts["Read-only account"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.buttons["Open Settings"].tap()
    // At the page that is meant, with the account's own above it.
    XCTAssertTrue(app.secureTextFields["settings.key"].waitForExistence(timeout: 5))
    app.backToSettings()
    openRelays(app)
    XCTAssertTrue(app.descendants(matching: .any)["relays.readOnly"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.textFields["relays.new"].waitForNonExistence(timeout: 5))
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
