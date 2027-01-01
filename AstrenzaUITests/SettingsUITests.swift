import XCTest

/// The settings on the synthetic fixture (`-AstrenzaAccountFixture account`, debug builds): editing the bootstrap
/// relays, and the diagnostics. No network; example hosts only. Each step is attached as a screenshot.
final class SettingsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func launchSettings() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    app.openSettings("reading")
    return app
  }

  @MainActor
  func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// Scrolls until the element is on screen, below the navigation bar (a form loads its rows lazily): up while it is
  /// below, down while it is above.
  @MainActor
  func scroll(_ app: XCUIApplication, to element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    let top = app.navigationBars.firstMatch
    func above() -> Bool { element.exists && top.exists && element.frame.minY < top.frame.maxY }
    func visible() -> Bool { element.exists && element.isHittable && !above() }
    for _ in 0..<12 where !visible() {
      if above() { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
    }
    XCTAssertTrue(visible(), "not on screen: \(element)", file: file, line: line)
  }

  /// The relay's row, by its whole text (an index relay's row adds ", Index relay"): the form shows rows lazily, so a
  /// count of rows on screen says nothing.
  @MainActor
  func relayRow(_ app: XCUIApplication, _ relay: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "settings.relay")
      .matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", relay, "\(relay),")).firstMatch
  }

  /// Types into the field of a new relay, which is empty.
  @MainActor
  func type(_ app: XCUIApplication, _ text: String) {
    let field = app.textFields["settings.newRelay"]
    scroll(app, to: field)
    field.tap()
    field.typeText(text)
  }

  @MainActor
  func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// A usable relay is added and saved; a refused entry is not added and says why, above the keyboard that stays up for
  /// it; one is removed. What is left unsaved is said on the first page, and the diagnostics open from there.
  @MainActor
  func testEditingTheBootstrapRelays() {
    let app = launchSettings()
    let save = app.buttons["settings.save"]
    XCTAssertFalse(save.isEnabled)

    // Return adds it, as the add button does.
    type(app, "wss://relay.example.com\n")
    let added = relayRow(app, "wss://relay.example.com")
    XCTAssertTrue(added.waitForExistence(timeout: 5))
    XCTAssertTrue(save.isEnabled)
    attach(app, "settings-relay-added")
    save.tap()
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 10))

    type(app, "https://relay.example.net")
    let add = app.buttons["settings.addRelay"]
    XCTAssertTrue(add.isHittable, "the keyboard covers the field")
    add.tap()
    let refusal = app.descendants(matching: .any)["settings.relayRefusal"]
    XCTAssertTrue(refusal.waitForExistence(timeout: 5))
    XCTAssertTrue(refusal.label.contains("https://relay.example.net is not a usable relay"), refusal.label)
    XCTAssertTrue(refusal.isHittable, "the keyboard covers the reason")
    // Save tries to add what is still in the field, and saves nothing without it.
    save.tap()
    XCTAssertTrue(refusal.exists && save.isEnabled)
    XCTAssertTrue(relayRow(app, "https://relay.example.net").waitForNonExistence(timeout: 5))
    attach(app, "settings-relay-refused")

    let remove = app.buttons["Remove wss://relay.example.com"]
    scroll(app, to: remove)
    remove.tap()
    XCTAssertTrue(added.waitForNonExistence(timeout: 5))
    XCTAssertTrue(refusal.waitForNonExistence(timeout: 5))
    XCTAssertTrue(save.isEnabled)

    app.backToSettings()
    let account = app.buttons["settings.account"]
    XCTAssertTrue(account.label.contains("Not saved"), account.label)
    attach(app, "settings-not-saved")
    app.openSettings("diagnostics")
    XCTAssertTrue(element(app, containing: "Newest events").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "110 of 120 follows covered (92%)").waitForExistence(timeout: 5))
    attach(app, "diagnostics")
    scroll(app, to: element(app, containing: "relay.example.net"))
    attach(app, "diagnostics-degraded")
  }
}
