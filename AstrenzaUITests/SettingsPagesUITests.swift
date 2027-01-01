import XCTest

/// The settings' first page and what stands on it (docs/spec.md, "Settings") with two synthetic accounts on the device.
/// No network. Each page is attached as a screenshot.
final class SettingsPagesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testThePages() {
    let app = launch()
    app.openSettings()
    attach(app, "settings-light")
    app.buttons.matching(identifier: "settings.account").element(boundBy: 1).tap()
    XCTAssertTrue(app.buttons["settings.showAccount"].waitForExistence(timeout: 5))
    attach(app, "settings-light-another-account")
    app.backToSettings()
    let pages = [
      "account", "signing", "reading", "mutes", "timelines", "display", "writing", "gestures", "links", "advanced",
      "about",
    ]
    app.walkSettings(pages) { attach(app, "settings-light-\($0)") }
    // The first page is at its end now.
    let first = app.buttons["settings.account"].firstMatch
    for part in 1...6 where !(first.exists && first.isHittable) {
      attach(app, "settings-light-\(part)")
      app.swipeDown()
    }
    app.closeSettings()
  }

  /// The accounts are dragged into order, and another one is shown from its page. One is removed there or while they
  /// are edited, and only after a question.
  @MainActor
  func testTheAccountsArePutInOrderAndShown() {
    let app = launch()
    app.openSettings()
    let accounts = app.buttons.matching(identifier: "settings.account")
    let labels = accounts.allElementsBoundByIndex.map(\.label)
    XCTAssertEqual(labels.count, 2)
    app.buttons["settings.edit"].tap()
    let handles = app.cells.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
    XCTAssertTrue(handles.element(boundBy: 1).waitForExistence(timeout: 5))
    XCTAssertEqual(handles.count, 2)
    attach(app, "settings-accounts-edited")
    handles.element(boundBy: 1).press(
      forDuration: 0.6, thenDragTo: handles.element(boundBy: 0), withVelocity: .slow, thenHoldForDuration: 1)
    app.buttons["settings.edit"].tap()
    XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
    XCTAssertEqual(accounts.allElementsBoundByIndex.map(\.label), labels.reversed())
    attach(app, "settings-accounts-reordered")

    accounts.element(boundBy: 0).tap()
    let show = app.buttons["settings.showAccount"]
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    let title = app.navigationBars.firstMatch.identifier
    app.buttons["settings.removeAccount"].firstMatch.tap()
    let question = app.alerts.firstMatch
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    attach(app, "settings-accounts-remove")
    question.buttons["Cancel"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    show.tap()
    XCTAssertTrue(show.waitForNonExistence(timeout: 10))
    let picture = app.buttons["home.accounts"]
    XCTAssertTrue(picture.waitForExistence(timeout: 10))
    XCTAssertTrue((picture.value as? String ?? "").contains(title), "\(title) is not shown")

    app.openSettings()
    XCTAssertEqual(accounts.count, 2)
    app.buttons["settings.edit"].tap()
    let remove = app.buttons.matching(identifier: "settings.removeAccount")
      .matching(NSPredicate(format: "NOT label CONTAINS %@", title)).firstMatch
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    remove.tap()
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    question.buttons["Remove"].tap()
    XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
    XCTAssertTrue(accounts.firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(accounts.count, 1)
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-two"]
    app.launch()
    XCTAssertTrue(app.buttons["home.accounts"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
