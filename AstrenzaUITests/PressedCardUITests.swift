import XCTest

/// A tap on what a long press lifted off a list (docs/spec.md, "Long press"). No network.
final class PressedCardUITests: XCTestCase {
  private static let post = "Rows: a new post."

  override func setUp() {
    continueAfterFailure = false
  }

  /// A post, somebody's picture and the heart, in the list and on the opened post.
  @MainActor
  func testATapOnTheCardOpensIt() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-rows"]
    app.launch()
    let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", Self.post)).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 20))
    sleep(1)
    let place = row.frame.minY
    let back = app.navigationBars.buttons.firstMatch

    row.buttons["row.text"].firstMatch.press(forDuration: 1.2)
    tapCard(app)
    let detail = app.descendants(matching: .any)["post.detail"]
    XCTAssertTrue(detail.waitForExistence(timeout: 10), "the lifted post opens nothing")
    let opened = app.descendants(matching: .any)["post.opened"].firstMatch
    XCTAssertTrue(opened.waitForExistence(timeout: 5))
    opened.press(forDuration: 1.2)
    tapCard(app)
    back.tap()
    XCTAssertTrue(detail.waitForNonExistence(timeout: 5), "the opened post was opened once more")
    XCTAssertEqual(row.frame.minY, place, accuracy: 1)

    row.buttons["row.avatar"].firstMatch.press(forDuration: 1.2)
    let mention = app.buttons["Mention"]
    XCTAssertTrue(mention.waitForExistence(timeout: 5))
    sleep(1)
    tap(app, above: mention)
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
    back.tap()

    // Nobody is known to have reacted: the button lifts without a card, and a tap on it does not react.
    let heart = row.buttons["row.action.react"]
    XCTAssertTrue(heart.waitForExistence(timeout: 10))
    heart.press(forDuration: 1.2)
    let bookmark = app.buttons["Bookmark"].firstMatch
    XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
    sleep(1)
    heart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(bookmark.waitForNonExistence(timeout: 5))
    sleep(1)
    XCTAssertFalse(heart.isSelected, "a tap on the lifted heart reacted")
  }

  /// The lifted post, over the menu with what can be done with it.
  @MainActor
  private func tapCard(_ app: XCUIApplication) {
    let reply = app.buttons.matching(NSPredicate(format: "label == 'Reply' AND identifier != 'row.action.reply'"))
      .firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 5))
    sleep(1)
    tap(app, above: reply)
    XCTAssertTrue(reply.waitForNonExistence(timeout: 5))
  }

  @MainActor
  private func tap(_ app: XCUIApplication, above entry: XCUIElement) {
    app.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: app.frame.midX, dy: entry.frame.minY - 60)
    ).tap()
  }
}
