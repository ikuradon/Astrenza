import XCTest

/// Posts that look like spam in a hashtag's list (docs/spec.md, "Search and hashtags") on the synthetic account, which
/// follows none of their authors (`FixtureTimeline.offers`). No network.
final class SpamUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// Each is one line that says why, and a tap shows it; the first post with a text is whole.
  @MainActor
  func testAFoldedPostSaysWhyAndShowsAtATap() {
    let app = openOffers()
    XCTAssertTrue(post("Synthetic lamps at half the price", in: app).waitForExistence(timeout: 5))
    let repeated = folded("Repeated text", in: app)
    XCTAssertTrue(repeated.waitForExistence(timeout: 5))
    XCTAssertTrue(folded("Many hashtags", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(post("SYNTHETIC LAMPS", in: app).waitForNonExistence(timeout: 5))
    attach(app, "spam-hashtag")
    repeated.tap()
    XCTAssertTrue(post("SYNTHETIC LAMPS", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(repeated.waitForNonExistence(timeout: 5))
    XCTAssertTrue(folded("Many hashtags", in: app).waitForExistence(timeout: 5))
    attach(app, "spam-shown")

    // A search folds them too.
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["search.clear"].tap()
    app.textFields["search.field"].tap()
    app.textFields["search.field"].typeText("lamps")
    XCTAssertTrue(folded("Repeated text", in: app).waitForExistence(timeout: 5))
    attach(app, "spam-search")
  }

  @MainActor
  func testTheLinesInTheDarkAndAtALargeTextSize() {
    attach(openOffers(appearance: .dark), "spam-hashtag-dark")
    for size in ["XL", "XXXL"] {
      let app = openOffers(size: "UICTContentSizeCategoryAccessibility" + size)
      for _ in 0..<12 where !folded("Many hashtags", in: app).isHittable { app.swipeUp(velocity: .slow) }
      XCTAssertTrue(folded("Many hashtags", in: app).isHittable)
      attach(app, "spam-hashtag-" + size)
    }
  }

  /// With "Strong" chosen in the settings, the sixth of many posts by one person is a line too.
  @MainActor
  func testStrongFoldsManyPostsByOnePerson() {
    let app = launch()
    chooseStrong(in: app, named: "spam-strong-settings")
    open("stall", in: app)
    XCTAssertTrue(post("Synthetic stall news, part 1.", in: app).waitForExistence(timeout: 5))
    let line = folded("Many posts", in: app)
    show(line, in: app)
    XCTAssertTrue(post("part 6", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(post("part 7", in: app).waitForNonExistence(timeout: 5))
    attach(app, "spam-strong")
    line.tap()
    XCTAssertTrue(post("part 7", in: app).waitForExistence(timeout: 5))
  }

  @MainActor
  func testStrongInTheDarkAndAtALargeTextSize() {
    for (size, appearance, name) in [
      (nil, XCUIDevice.Appearance.dark, "dark"), ("UICTContentSizeCategoryAccessibilityXL", .light, "XL"),
    ] {
      let app = launch(size: size, appearance: appearance)
      chooseStrong(in: app, named: "spam-strong-settings-" + name)
      open("stall", in: app)
      show(folded("Many posts", in: app), in: app)
      attach(app, "spam-strong-" + name)
    }
  }

  @MainActor
  private func chooseStrong(in app: XCUIApplication, named name: String) {
    app.openSettings("mutes")
    let picker = app.buttons["settings.spamFolding"]
    show(picker, in: app)
    picker.tap()
    let strong = app.buttons["Strong"]
    XCTAssertTrue(strong.waitForExistence(timeout: 5))
    strong.tap()
    XCTAssertTrue(strong.waitForNonExistence(timeout: 5))
    attach(app, name)
    app.closeSettings()
  }

  /// Scrolls up until the element is wholly above the tab bar.
  @MainActor
  private func show(_ element: XCUIElement, in app: XCUIApplication) {
    let end = app.windows.firstMatch.frame.maxY - 100
    for _ in 0..<20 where !(element.exists && element.isHittable && element.frame.maxY < end) {
      app.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(element.isHittable, "\(element) never showed")
  }

  @MainActor
  private func openOffers(size: String? = nil, appearance: XCUIDevice.Appearance = .light) -> XCUIApplication {
    let app = launch(size: size, appearance: appearance)
    open("offers", in: app)
    XCTAssertTrue(post("A synthetic lamp I built myself", in: app).waitForExistence(timeout: 5))
    return app
  }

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
  private func open(_ hashtag: String, in app: XCUIApplication) {
    XCTAssertTrue(app.tabBars.buttons["Search"].waitForExistence(timeout: 10))
    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("#\(hashtag)\n")
    XCTAssertTrue(app.navigationBars["#\(hashtag)"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func post(_ text: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  private func folded(_ reason: String, in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(identifier: "row.folded").matching(NSPredicate(format: "label CONTAINS %@", reason)).firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
