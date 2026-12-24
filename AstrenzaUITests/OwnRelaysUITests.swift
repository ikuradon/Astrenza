import XCTest

/// "My relays only" (docs/spec.md, "Relays and data") on the synthetic account, whose relays have nothing of two of the
/// people it follows. No network.
final class OwnRelaysUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// The setting says what it leaves out and what it does not hold for, the diagnostics who is missing, and a post that is
  /// not found where it was looked for. Home stays where it was.
  @MainActor
  func testReadingMyRelaysOnlySaysWhatIsMissing() {
    let app = launch()
    let home = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(home.waitForExistence(timeout: 10))
    home.swipeUp()
    sleep(1)
    let label = app.cells.element(boundBy: 1).label
    let read = app.cells.matching(NSPredicate(format: "label == %@", label)).firstMatch
    let place = read.frame.minY
    app.openSettings()
    turnOn(in: app)
    attach(app, "own-relays-turned-on")
    let missing = app.staticTexts["settings.missingPeople"]
    XCTAssertTrue(missing.waitForExistence(timeout: 5))
    XCTAssertTrue(missing.label.contains("2 of the 120"), missing.label)
    show(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Writing is not reading'")).firstMatch, in: app)
    attach(app, "own-relays-setting")
    let save = app.buttons["settings.save"]
    save.tap()
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 10))

    let diagnostics = app.buttons["settings.diagnostics"]
    show(diagnostics, in: app)
    diagnostics.tap()
    let person = app.staticTexts.matching(identifier: "diagnostics.unseen").firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    attach(app, "own-relays-diagnostics")
    app.navigationBars.buttons.firstMatch.tap()
    app.closeSettings()
    XCTAssertTrue(home.waitForExistence(timeout: 10))
    XCTAssertTrue(read.waitForExistence(timeout: 5))
    sleep(1)
    XCTAssertEqual(read.frame.minY, place, accuracy: 1, "Home moved")
    attach(app, "own-relays-home")

    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("no relay has")
    let orphan = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS 'A synthetic reply to a note no relay has.'")).firstMatch
    XCTAssertTrue(orphan.waitForExistence(timeout: 5))
    orphan.tap()
    let missingPost = app.descendants(matching: .any).matching(identifier: "post.missing")
      .matching(NSPredicate(format: "label CONTAINS 'Only your own relays were asked.'")).firstMatch
    XCTAssertTrue(missingPost.waitForExistence(timeout: 10))
    app.swipeDown()
    attach(app, "own-relays-missing-post")
  }

  @MainActor
  func testTheSettingAtAnAccessibilitySizeInDark() {
    let app = launch(size: "UICTContentSizeCategoryAccessibilityXL", appearance: .dark)
    app.openSettings()
    turnOn(in: app)
    show(app.staticTexts["settings.ownRelaysOnly"], in: app)
    attach(app, "own-relays-setting-large")
    show(app.staticTexts["settings.missingPeople"], in: app)
    attach(app, "own-relays-missing-large")
  }

  // MARK: Steps

  @MainActor
  private func launch(size: String? = nil, appearance: XCUIDevice.Appearance = .light) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    return app
  }

  @MainActor
  private func turnOn(in app: XCUIApplication) {
    let picker = app.buttons["settings.mode"]
    show(picker, in: app)
    picker.tap()
    let own = app.buttons["My relays only"]
    XCTAssertTrue(own.waitForExistence(timeout: 5))
    own.tap()
    XCTAssertTrue(app.staticTexts["settings.ownRelaysOnly"].waitForExistence(timeout: 5))
  }

  /// Scrolls the form up until the element is wholly on screen.
  @MainActor
  private func show(_ element: XCUIElement, in app: XCUIApplication) {
    let screen = app.windows.firstMatch.frame
    for _ in 0..<20 {
      if element.exists, element.isHittable, element.frame.maxY < screen.maxY - 40 { return }
      app.swipeUp(velocity: .slow)
    }
    XCTFail("\(element) never showed")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
