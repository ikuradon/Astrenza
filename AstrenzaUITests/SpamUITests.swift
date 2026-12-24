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
    XCTAssertTrue(repeated.exists)
    XCTAssertTrue(folded("Many hashtags", in: app).exists)
    XCTAssertFalse(post("SYNTHETIC LAMPS", in: app).exists)
    attach(app, "spam-hashtag")
    repeated.tap()
    XCTAssertTrue(post("SYNTHETIC LAMPS", in: app).waitForExistence(timeout: 5))
    XCTAssertFalse(repeated.exists)
    XCTAssertTrue(folded("Many hashtags", in: app).exists)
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

  @MainActor
  private func openOffers(size: String? = nil, appearance: XCUIDevice.Appearance = .light) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = XCUIApplication()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(app.tabBars.buttons["Search"].waitForExistence(timeout: 10))
    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("#offers\n")
    XCTAssertTrue(app.navigationBars["#offers"].waitForExistence(timeout: 5))
    XCTAssertTrue(post("A synthetic lamp I built myself", in: app).waitForExistence(timeout: 5))
    return app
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
