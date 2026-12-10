import XCTest

/// The account screens on the synthetic fixture (`-AstrenzaAccountFixture`, debug builds): the entry, the Home status
/// placeholder, the settings and relay diagnostics. No network, no store. Each screen is attached as a screenshot.
final class AccountScreensUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func launch(_ fixture: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    app.launch()
    return app
  }

  /// The first element whose label contains the text (SwiftUI may combine a row into one element).
  @MainActor
  func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// Swipes up until the element is on screen (forms and lists load their rows lazily).
  @MainActor
  func scroll(_ app: XCUIApplication, to element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp() }
    XCTAssertTrue(element.exists, file: file, line: line)
  }

  @MainActor
  func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor
  func testEntryFindsTheAccountAndStartsReadOnly() {
    let app = launch("entry")
    let field = app.textFields["entry.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["entry.lookUp"].isEnabled)
    field.tap()
    field.typeText("reader@example.com")
    app.buttons["entry.lookUp"].tap()
    let confirm = app.buttons["entry.confirm"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Example Reader").exists)
    XCTAssertTrue(element(app, containing: "Follows 120").exists)
    attach(app, "entry-found")
    confirm.tap()
    XCTAssertTrue(element(app, containing: "Newest events").waitForExistence(timeout: 10))
    attach(app, "home-status")
  }

  @MainActor
  func testAnUnknownAddressShowsAProblemWithoutTheAddress() {
    let app = launch("entry")
    let field = app.textFields["entry.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText("nobody@example.com")
    app.buttons["entry.lookUp"].tap()
    let problems = app.descendants(matching: .any).matching(identifier: "entry.problem")
    XCTAssertTrue(problems.firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "does not know this name").exists)
    // The label and its icon carry the identifier; neither repeats the address.
    for problem in problems.allElementsBoundByIndex {
      XCTAssertFalse(problem.label.contains("nobody"))
      XCTAssertFalse(problem.label.contains("example.com"))
    }
    attach(app, "entry-problem")
  }

  /// The entry's loading card while discovery reads the account's lists (the fixture holds it there): the spinner and
  /// its text are centered in the row as one group, at the default text size and at an accessibility size, and the text
  /// stays inside the screen.
  @MainActor
  func testTheLoadingCardIsCentered() {
    for size in ["default", "UICTContentSizeCategoryAccessibilityXL"] {
      let app = XCUIApplication()
      app.launchArguments += ["-AstrenzaAccountFixture", "entry-pending"]
      if size != "default" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
      app.launch()
      let field = app.textFields["entry.field"]
      XCTAssertTrue(field.waitForExistence(timeout: 10))
      field.tap()
      // Return submits the lookup and puts the keyboard away.
      field.typeText("reader@example.com\n")
      let reading = element(app, containing: "Reading the account")
      XCTAssertTrue(reading.waitForExistence(timeout: 10))
      scroll(app, to: reading)
      attach(app, "entry-loading-\(size)")
      let text = app.staticTexts["entry.status"]
      let spinner = app.activityIndicators["entry.status.spinner"]
      XCTAssertTrue(text.exists)
      XCTAssertTrue(spinner.exists)
      let screen = app.windows.firstMatch.frame
      XCTAssertEqual(spinner.frame.midX, screen.midX, accuracy: 2)
      XCTAssertEqual(text.frame.midX, screen.midX, accuracy: 2)
      XCTAssertLessThan(spinner.frame.maxY, text.frame.minY)
      XCTAssertTrue(screen.contains(text.frame))
    }
  }

  @MainActor
  func testSettingsValidateTheBootstrapRelaysAndDiagnosticsOpen() {
    let app = launch("account")
    XCTAssertTrue(element(app, containing: "Newest events").waitForExistence(timeout: 10))
    app.tabBars.buttons["Settings"].tap()
    XCTAssertTrue(element(app, containing: "Relay budget").waitForExistence(timeout: 10))
    attach(app, "settings")
    let newRelay = app.textFields["settings.newRelay"]
    scroll(app, to: newRelay)
    newRelay.tap()
    newRelay.typeText("https://relay.example.com")
    app.buttons["settings.addRelay"].tap()
    let problem = element(app, containing: "not a usable relay")
    XCTAssertTrue(problem.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["settings.save"].isEnabled)
    attach(app, "settings-problem")
    app.tabBars.buttons["Home"].tap()
    app.buttons["Relay diagnostics"].tap()
    XCTAssertTrue(element(app, containing: "110 of 120 follows covered (92%)").waitForExistence(timeout: 10))
    attach(app, "diagnostics")
    let degraded = element(app, containing: "relay.example.net")
    scroll(app, to: degraded)
    attach(app, "diagnostics-degraded")
  }
}
