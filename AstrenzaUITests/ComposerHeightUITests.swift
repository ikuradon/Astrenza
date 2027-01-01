import XCTest

/// How high the composer's sheet stands (docs/spec.md, "The composer"), on the fixture account that writes. No network.
final class ComposerHeightUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer"]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func compose(_ app: XCUIApplication) -> XCUIElement {
    app.buttons["home.compose"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    return text
  }

  /// It stands low on the keyboard, grows with the text, goes where it is pulled, and closes from there with its draft.
  /// Nothing behind it moves. A text longer than the screen scrolls above the keyboard.
  @MainActor
  func testItOpensLowGrowsAndIsPulled() {
    let app = launch()
    let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "Synthetic note 39:")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    let (place, screen) = (row.frame, app.frame.height)
    let (text, post, bar) = (compose(app), app.buttons["composer.post"], app.navigationBars["New post"])
    XCTAssertGreaterThan(post.frame.minY, screen / 3, "out of the thumb's reach")
    XCTAssertEqual(row.frame, place)
    attach(app, "height-low")

    text.typeText("One line")
    let low = text.frame.height
    text.typeText((2...6).map { "\nLine \($0)" }.joined())
    XCTAssertGreaterThan(text.frame.height, low + 40, "it did not grow")
    XCTAssertGreaterThan(bar.frame.minY, 100, "more than the text needs")
    attach(app, "height-grown")

    let handle = app.buttons["composer.height"]
    pull(bar, by: -250)
    XCTAssertLessThan(bar.frame.minY, 100, "not full")
    attach(app, "height-full")
    pull(handle, by: 250)
    XCTAssertGreaterThan(post.frame.minY, screen / 3, "not low")
    XCTAssertLessThan(text.frame.height, low + 20)
    XCTAssertEqual(row.frame, place)
    pull(handle, by: -250)
    XCTAssertLessThan(bar.frame.minY, 100, "not full")
    pull(bar, by: 250)
    XCTAssertGreaterThan(post.frame.minY, screen / 3, "not low")
    pull(handle, by: 200)
    XCTAssertTrue(text.waitForNonExistence(timeout: 5), "it did not close")
    XCTAssertEqual((compose(app).value as? String)?.hasSuffix("Line 6"), true)

    text.typeText((7...30).map { "\nLine \($0)" }.joined())
    XCTAssertGreaterThan(text.frame.height, 200)
    XCTAssertLessThanOrEqual(text.frame.maxY, app.keyboards.firstMatch.frame.minY)
    XCTAssertTrue(post.isHittable)
  }

  /// A finger that rests on the text takes the cursor along, wherever it goes. One that is drawn over it at once pulls the
  /// sheet.
  @MainActor
  func testAFingerHeldOnTheTextDoesNotClose() {
    let app = launch()
    let text = compose(app)
    text.typeText("Some words\nSome more\nThe last")
    let place = text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 200, dy: 18))
    place.tap()
    // Not a double tap.
    Thread.sleep(forTimeInterval: 1)
    place.press(
      forDuration: 1, thenDragTo: place.withOffset(CGVector(dx: 0, dy: 110)), withVelocity: .slow,
      thenHoldForDuration: 0.4)
    XCTAssertFalse(text.waitForNonExistence(timeout: 2), "it closed")
    attach(app, "height-held")
    pull(text, by: 200)
    XCTAssertTrue(text.waitForNonExistence(timeout: 5), "it did not close")
  }

  @MainActor
  private func pull(_ element: XCUIElement, by distance: CGFloat) {
    let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)))
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
