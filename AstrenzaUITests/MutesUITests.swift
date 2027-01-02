import XCTest

/// Muting and hiding (docs/spec.md, "Mutes") on the read-only synthetic account: nothing is signed for it. No network.
final class MutesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testAPersonIsMutedFromAPostAndAWordInTheSettings() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    app.launch()
    let post = app.cells.containing(NSPredicate(format: "label CONTAINS 'Synthetic note 39'")).firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 10))
    // The one below it is hidden: it goes at once.
    let other = app.cells.containing(NSPredicate(format: "label CONTAINS 'Synthetic picture'")).firstMatch
    other.buttons["row.action.more"].tap()
    XCTAssertTrue(app.buttons["Hide post"].waitForExistence(timeout: 5))
    app.buttons["Hide post"].tap()
    XCTAssertTrue(other.waitForNonExistence(timeout: 5), "the hidden post stays")

    post.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(forDuration: 1)
    let mute = app.buttons["Mute @Example Author 5"]
    XCTAssertTrue(mute.waitForExistence(timeout: 5))
    mute.tap()
    let week = app.buttons["For 1 week"]
    XCTAssertTrue(week.waitForExistence(timeout: 5))
    attach(app, "mute-times")
    week.tap()
    XCTAssertTrue(week.waitForNonExistence(timeout: 5))
    // It dims where it is, and a pull takes it away.
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    let list = app.descendants(matching: .any)["timeline.list"].firstMatch
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(post.waitForNonExistence(timeout: 10))

    changeThePage(app)
  }

  /// The pause of the person and their removal, the hidden post shown again, then a word. Nothing is tapped once the
  /// keyboard has moved the page.
  @MainActor
  private func changeThePage(_ app: XCUIApplication) {
    app.openSettings("mutes")
    let person = item(app, "Example Author 5")
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    app.buttons.matching(identifier: "mutes.pause").firstMatch.tap()
    let paused = expectation(for: NSPredicate(format: "label CONTAINS 'paused'"), evaluatedWith: person)
    XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 5), .completed, person.label)
    attach(app, "mutes-paused")
    person.swipeLeft()
    app.buttons["Delete"].firstMatch.tap()
    XCTAssertTrue(person.waitForNonExistence(timeout: 5))
    // It lies over the rows below until then.
    XCTAssertTrue(app.buttons["undo"].waitForNonExistence(timeout: 15))

    let hidden = app.descendants(matching: .any).matching(identifier: "mutes.hidden").firstMatch
    let again = app.buttons["mutes.showAgain"].firstMatch
    for _ in 0..<4 where !(again.exists && again.isHittable) { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(hidden.label.contains("Synthetic picture"), hidden.label)
    attach(app, "mutes-hidden")
    again.tap()
    XCTAssertTrue(hidden.waitForNonExistence(timeout: 5))

    let entry = app.textFields["mutes.entry"]
    entry.tap()
    entry.typeText("spoiler\n")
    XCTAssertTrue(item(app, "spoiler").waitForExistence(timeout: 5))
    attach(app, "mutes")

    // A private key pasted into the wrong field is not kept on the list.
    entry.tap()
    entry.typeText("nsec1")
    XCTAssertTrue(app.staticTexts["timelines.keyRefused"].waitForExistence(timeout: 5))
    XCTAssertFalse((entry.value as? String)?.contains("nsec1") == true)
  }

  @MainActor
  private func item(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "mutes.item")
      .matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
