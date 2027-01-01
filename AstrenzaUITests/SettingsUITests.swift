import XCTest

/// The settings on the synthetic fixture (`-AstrenzaAccountFixture account`, debug builds): editing the bootstrap
/// relays at the default text size and at an accessibility size. No network; example hosts only. Each step is attached
/// as a screenshot.
final class SettingsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func launchSettings(size: String? = nil) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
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

  /// Types the relay into the empty field and submits it.
  @MainActor
  func type(_ app: XCUIApplication, relay: String) {
    let field = app.textFields["settings.newRelay"]
    scroll(app, to: field)
    field.tap()
    // Return adds it, as the add button does.
    field.typeText("\(relay)\n")
  }

  @MainActor
  func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor
  func testEditingTheBootstrapRelays() {
    editTheBootstrapRelays(size: nil, name: "default")
  }

  @MainActor
  func testEditingTheBootstrapRelaysAtAnAccessibilitySize() {
    editTheBootstrapRelays(size: "UICTContentSizeCategoryAccessibilityXL", name: "accessibility")
  }

  /// A usable relay is added and saved; a refused entry is not added and says why; a removed default comes back with
  /// the defaults; Save follows the draft and Revert drops it. The field, the add button and the remove buttons stay
  /// usable at the size given. (Each entry is typed into an empty field: a refused one stays in the field, truncated at
  /// an accessibility size, where deleting it key by key misses part of it.)
  @MainActor
  func editTheBootstrapRelays(size: String?, name: String) {
    let app = launchSettings(size: size)
    attach(app, "settings-\(name)")
    let save = app.buttons["settings.save"]
    XCTAssertFalse(save.isEnabled)

    type(app, relay: "wss://relay.example.com")
    let added = relayRow(app, "wss://relay.example.com")
    XCTAssertTrue(added.waitForExistence(timeout: 5))
    XCTAssertTrue(save.isEnabled)
    scroll(app, to: added)
    attach(app, "settings-\(name)-added")
    save.tap()
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 10))

    type(app, relay: "https://relay.example.net")
    let refusal = app.descendants(matching: .any)["settings.relayRefusal"]
    XCTAssertTrue(refusal.waitForExistence(timeout: 5))
    XCTAssertTrue(refusal.label.contains("https://relay.example.net is not a usable relay"), refusal.label)
    XCTAssertTrue(relayRow(app, "https://relay.example.net").waitForNonExistence(timeout: 5))
    // Save tries to add what is still in the field.
    save.tap()
    XCTAssertTrue(refusal.exists && save.isEnabled)
    XCTAssertTrue(relayRow(app, "https://relay.example.net").waitForNonExistence(timeout: 5))
    attach(app, "settings-\(name)-refused")

    let first = relayRow(app, "wss://yabu.me")
    // The first relay is above, and the form loads it only once it comes near the screen.
    for _ in 0..<15 where !first.exists { app.swipeDown(velocity: .slow) }
    scroll(app, to: first)
    let remove = app.buttons["Remove wss://yabu.me"]
    XCTAssertTrue(remove.isHittable)
    remove.tap()
    XCTAssertTrue(relayRow(app, "wss://yabu.me").waitForNonExistence(timeout: 5))
    XCTAssertTrue(refusal.waitForNonExistence(timeout: 5))
    XCTAssertTrue(save.isEnabled)
    let restore = app.buttons["settings.restoreRelays"]
    scroll(app, to: restore)
    restore.tap()
    // The added relay's row was the one just above the field, so it would still be loaded here.
    XCTAssertTrue(relayRow(app, "wss://directory.yabu.me").waitForExistence(timeout: 5))
    XCTAssertTrue(relayRow(app, "wss://relay.example.com").waitForNonExistence(timeout: 5))
    for _ in 0..<15 where !first.exists { app.swipeDown(velocity: .slow) }
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    attach(app, "settings-\(name)-restored")
    XCTAssertTrue(save.isEnabled)
    closeAndComeBack(app)
    XCTAssertTrue(save.isEnabled)
    app.buttons["settings.revert"].tap()
    let saved = relayRow(app, "wss://relay.example.com")
    for _ in 0..<15 where !saved.exists { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(saved.waitForExistence(timeout: 5))
    XCTAssertFalse(save.isEnabled)
  }
  /// Left and closed without a word, and nothing is lost: the rows that lead there say that it is not saved.
  @MainActor
  private func closeAndComeBack(_ app: XCUIApplication) {
    app.navigationBars.buttons.firstMatch.tap()
    let row = app.buttons["settings.reading"]
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertTrue(row.label.contains("Not saved"), row.label)
    attach(app, "settings-not-saved")
    app.closeSettings()
    app.openSettings()
    let account = app.buttons["settings.account"]
    XCTAssertTrue(account.label.contains("Not saved"), account.label)
    app.openSettings("reading")
  }
}
