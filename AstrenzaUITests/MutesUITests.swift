import XCTest

/// Muting (docs/spec.md, "Mutes") on the read-only synthetic account: nothing is signed for it. No network.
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
    post.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(forDuration: 1)
    let mute = app.buttons["Mute @Example Author 5"]
    XCTAssertTrue(mute.waitForExistence(timeout: 5))
    mute.tap()
    let question = app.alerts["Mute @Example Author 5?"]
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    attach(app, "mute-question")
    question.buttons["For 1 week"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    // It dims where it is, and a pull takes it away.
    XCTAssertTrue(post.exists)
    let list = app.descendants(matching: .any)["timeline.list"].firstMatch
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(post.waitForNonExistence(timeout: 10))

    app.openSettings("mutes")
    XCTAssertTrue(item(app, "Example Author 5").waitForExistence(timeout: 5))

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

    app.buttons.matching(identifier: "mutes.remove").firstMatch.tap()
    XCTAssertTrue(item(app, "Example Author 5").waitForNonExistence(timeout: 5))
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
