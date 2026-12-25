import XCTest

/// "Storage" in the settings (docs/spec.md, "Storage") on two synthetic accounts with stores and pictures of their own
/// (`FixtureStorage`). No network.
final class StorageUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testThePageSaysHowMuchGoesBeforeItGoes() {
    let app = open()
    attach(app, "storage")

    // Old posts: nothing changes until the question is answered.
    let age = app.buttons["storage.postAge"]
    reach(age, in: app)
    choose("30 days", from: age, in: app)
    let question = app.alerts["Delete old posts?"]
    XCTAssertTrue(question.waitForExistence(timeout: 10))
    XCTAssertTrue(question.staticTexts.containing(says("1,280 posts")).firstMatch.exists, question.debugDescription)
    attach(app, "storage-question")
    question.buttons["Cancel"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    XCTAssertTrue(shows(age, "For ever"), age.debugDescription)

    choose("30 days", from: age, in: app)
    XCTAssertTrue(question.waitForExistence(timeout: 10))
    // Dark from here on: long enough before the next screenshot for the change to be over.
    XCUIDevice.shared.appearance = .dark
    question.buttons["Delete"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    app.swipeUp()
    let outcome = app.staticTexts["storage.outcome"]
    XCTAssertTrue(outcome.waitForExistence(timeout: 30))
    XCTAssertTrue(says("1,280 old posts were deleted.").evaluate(with: outcome), outcome.label)
    XCTAssertTrue(shows(age, "30 days"), age.debugDescription)
    app.swipeUp()
    // Home's place holds the newer posts of the account shown, and its row says so.
    let held = NSPredicate(format: "identifier == 'storage.account' AND label CONTAINS 'you stopped reading there'")
    XCTAssertTrue(app.descendants(matching: .any).matching(held).firstMatch.waitForExistence(timeout: 5))
    attach(app, "storage-cleaned")

    let delete = app.buttons["storage.deletePictures"]
    for _ in 0..<10 where !delete.isHittable { app.swipeDown(velocity: .slow) }
    delete.tap()
    let sure = app.alerts["Delete all pictures?"]
    XCTAssertTrue(sure.waitForExistence(timeout: 5))
    sure.buttons["Delete"].tap()
    let isOff = expectation(for: NSPredicate(format: "isEnabled == false"), evaluatedWith: delete)
    XCTAssertEqual(XCTWaiter.wait(for: [isOff], timeout: 10), .completed)
    // No further than the top: the next swipe would take the sheet away.
    let total = app.descendants(matching: .any)["storage.total"].firstMatch
    for _ in 0..<10 where !total.isHittable { app.swipeDown(velocity: .slow) }
    attach(app, "storage-dark")
  }

  @MainActor
  func testThePageFitsALargeText() {
    let app = open("-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL")
    attach(app, "storage-large")
    for page in 1...4 {
      app.swipeUp(velocity: .slow)
      attach(app, "storage-large-\(page)")
    }
  }

  // MARK: - Helpers

  @MainActor
  private func open(_ arguments: String...) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-two"] + arguments
    app.launch()
    app.openSettings()
    let link = app.descendants(matching: .any)["settings.storage"].firstMatch
    reach(link, in: app)
    link.tap()
    XCTAssertTrue(app.descendants(matching: .any)["storage.total"].firstMatch.waitForExistence(timeout: 30))
    return app
  }

  @MainActor
  private func reach(_ element: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<20 where !element.exists || !element.isHittable { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(element.isHittable)
  }

  @MainActor
  private func choose(_ limit: String, from picker: XCUIElement, in app: XCUIApplication) {
    picker.tap()
    let entry = app.buttons[limit]
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    entry.tap()
  }

  /// A picker's value is in its label or its value, as iOS likes.
  @MainActor
  private func shows(_ picker: XCUIElement, _ limit: String) -> Bool {
    let isShown = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", limit, limit)
    return XCTWaiter.wait(for: [expectation(for: isShown, evaluatedWith: picker)], timeout: 10) == .completed
  }

  private func says(_ words: String) -> NSPredicate { NSPredicate(format: "label CONTAINS %@", words) }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
