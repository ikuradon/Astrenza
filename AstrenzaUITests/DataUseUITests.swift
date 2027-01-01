import XCTest

/// "Data use" in the settings (docs/spec.md, "Data use") on the fixture account's synthetic numbers (`FixtureDataUse`).
/// No network.
final class DataUseUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// A relay that sends much and little new stands first and says so; its page says the rest; and a reset leaves nothing.
  @MainActor
  func testThePageNamesTheRelayThatBringsLittleNew() {
    let app = open()
    attach(app, "data-use")
    let relays = app.descendants(matching: .any).matching(identifier: "dataUse.relay")
    let first = relays.firstMatch
    reach(first, in: app)
    XCTAssertTrue(says("busy.example.com").evaluate(with: first), first.label)
    XCTAssertTrue(says("41,000 events, 9% new").evaluate(with: first), first.label)
    app.swipeUp()
    attach(app, "data-use-relays")
    for _ in 0..<5 where !first.isHittable { app.swipeDown(velocity: .slow) }
    first.tap()
    let new = app.descendants(matching: .any)["dataUse.relay.new"].firstMatch
    XCTAssertTrue(new.waitForExistence(timeout: 5))
    XCTAssertTrue(says("3,690 (9%)").evaluate(with: new), new.label)
    attach(app, "data-use-relay")
    app.navigationBars.buttons.firstMatch.tap()

    XCUIDevice.shared.appearance = .dark
    let today = app.buttons["Today"]
    // Under the bar it counts as hittable, and the bar takes the tap.
    let bar = app.navigationBars["Data use"].frame.maxY
    for _ in 0..<5 where !today.exists || today.frame.minY < bar { app.swipeDown(velocity: .slow) }
    today.tap()
    XCTAssertTrue(today.wait(for: \.isSelected, toEqual: true, timeout: 5))
    attach(app, "data-use-today-dark")
    let reset = app.buttons["dataUse.reset"]
    reach(reset, in: app)
    attach(app, "data-use-relays-dark")
    reset.tap()
    let question = app.alerts["Reset data use?"]
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    attach(app, "data-use-question")
    question.buttons["Reset"].tap()
    XCTAssertTrue(relays.firstMatch.waitForNonExistence(timeout: 5))
    attach(app, "data-use-empty")

    app.navigationBars.buttons.firstMatch.tap()
    app.descendants(matching: .any)["settings.dataUse"].firstMatch.tap()
    let month = app.buttons["This month"]
    XCTAssertTrue(month.wait(for: \.isSelected, toEqual: true, timeout: 5), "the page opened with what it showed last")
  }

  /// What iOS measured stands apart from the app's own count, the newest day first; and in Low Power Mode the page says
  /// what is done less.
  @MainActor
  func testThePageSaysWhatIOSMeasuredAndThatPowerIsSaved() {
    for (look, app) in [("light", XCUIApplication.inEnglish()), ("ja-dark", .inJapanese())] {
      XCUIDevice.shared.appearance = look == "light" ? .light : .dark
      open("-AstrenzaLowPower", "YES", in: app)
      XCTAssertTrue(app.descendants(matching: .any)["dataUse.lowPower"].firstMatch.waitForExistence(timeout: 5))
      attach(app, "data-use-low-power-\(look)")
      let days = app.buttons["dataUse.measured.days"].firstMatch
      reach(days, in: app)
      attach(app, "data-use-measured-\(look)")
      days.tap()
      XCTAssertTrue(app.descendants(matching: .any)["dataUse.total"].firstMatch.waitForNonExistence(timeout: 5))
      attach(app, "data-use-measured-days-\(look)")
      app.terminate()
    }
  }

  @MainActor
  func testThePageFitsALargeText() {
    let app = open("-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL")
    attach(app, "data-use-large")
    let first = app.descendants(matching: .any)["dataUse.relay"].firstMatch
    for page in 1...5 {
      app.swipeUp(velocity: .slow)
      attach(app, "data-use-large-\(page)")
    }
    for _ in 0..<20 where !first.exists || !first.isHittable { app.swipeDown(velocity: .slow) }
    first.tap()
    XCTAssertTrue(app.navigationBars["Relay"].waitForExistence(timeout: 5))
    attach(app, "data-use-large-relay")
  }

  // MARK: - Helpers

  @MainActor @discardableResult
  private func open(_ arguments: String..., in app: XCUIApplication = .inEnglish()) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", "account"] + arguments
    app.launch()
    app.openSettings("dataUse")
    XCTAssertTrue(app.descendants(matching: .any)["dataUse.total"].firstMatch.waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func reach(_ element: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<20 where !element.exists || !element.isHittable { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(element.isHittable)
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
