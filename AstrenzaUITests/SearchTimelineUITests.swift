import XCTest

/// A search kept as a timeline (docs/spec.md, "Timelines") on the synthetic account, whose first relay searches. No
/// network.
final class SearchTimelineUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// Search, "Keep as a timeline", and the timeline lists what the relay found.
  @MainActor
  func testASearchIsKeptAsATimeline() {
    let app = launch()
    findOnRelays(app)
    attach(app, "search-timeline-keep")
    app.buttons["search.keep"].tap()
    XCTAssertTrue(app.buttons["timelines.cancel"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textFields["timelines.filter.search"].value as? String, "walk")
    XCTAssertTrue(
      app.staticTexts["wss://relay.example.com"].waitForExistence(timeout: 5), "the relay the search went to")
    attach(app, "search-timeline-form")
    app.buttons["timelines.save"].tap()
    let show = app.alerts.buttons["Show it"]
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    attach(app, "search-timeline-added")
    show.tap()
    XCTAssertTrue(post("found on a relay", in: app).waitForExistence(timeout: 10))
    XCTAssertTrue(post("Synthetic note", in: app).waitForNonExistence(timeout: 5))
    XCTAssertEqual(app.buttons["home.timeline"].value as? String, "walk · relay.example.com")
    attach(app, "search-timeline")

    app.tabBars.buttons["Search"].tap()
    let keep = app.buttons["search.keep"]
    XCTAssertTrue(keep.waitForExistence(timeout: 5))
    XCTAssertFalse(keep.isEnabled, "it is a timeline already")
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account", "-AstrenzaFixturePositions", "fresh"]
    app.launch()
    XCTAssertTrue(app.buttons["home.timeline"].waitForExistence(timeout: 10))
    return app
  }

  /// Searches on relays, down to the button that keeps the search.
  @MainActor
  private func findOnRelays(_ app: XCUIApplication) {
    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("walk\n")
    let keep = app.buttons["search.keep"]
    _ = keep.waitForExistence(timeout: 5)
    // By small steps over a keyboard: a swipe takes what is hidden behind one past the screen's top.
    let (from, to) = (CGVector(dx: 0.02, dy: 0.5), CGVector(dx: 0.02, dy: 0.3))
    for _ in 0..<30 where !(keep.exists && keep.isHittable) {
      app.coordinate(withNormalizedOffset: from).press(
        forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: to), withVelocity: .default,
        thenHoldForDuration: 0.1)
    }
    XCTAssertTrue(keep.isHittable)
  }

  @MainActor
  private func post(_ text: String, in app: XCUIApplication) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
