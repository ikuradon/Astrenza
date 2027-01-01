import XCTest

/// Posts that look like spam in a hashtag's list (docs/spec.md, "Search and hashtags") on the synthetic account, which
/// follows none of their authors (`FixtureTimeline.offers`). No network.
final class SpamUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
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
  private func openOffers() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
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
