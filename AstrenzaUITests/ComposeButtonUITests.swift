import XCTest

/// The button for a new post where the user wants it (docs/spec.md, "The compose button"). No network.
final class ComposeButtonUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// Dragged to the left edge, it stands there in Home, and a drag from it opens its fan. In the tab bar a tap opens the
  /// composer and the tab stays, and the tab that made room opens from the menu of the account's picture. Chosen anew while
  /// another tab than Home is shown, the bar changes under it.
  @MainActor
  func testTheButtonIsMovedAndPutIntoTheTabBar() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += [
      "-AstrenzaAccountFixture", "account-writer-rows", "-AstrenzaFixturePicker", "synthetic",
    ]
    app.launch()
    movesToTheLeft(app)
    opensItsFan(app)
    goesIntoTheBar(app)

    let bar = app.tabBars.firstMatch
    bar.buttons["Mentions"].tap()
    XCTAssertTrue(app.navigationBars["Mentions"].waitForExistence(timeout: 5))
    bar.buttons["New post"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    XCTAssertTrue(bar.buttons["Mentions"].isSelected)
    XCTAssertTrue(app.navigationBars["Mentions"].exists)

    bar.buttons["Home"].tap()
    app.buttons["home.accounts"].tap()
    let entry = app.buttons["home.tab"]
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    attach(app, "compose-menu")
    entry.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["home.accounts"].waitForExistence(timeout: 5))
    changesUnderAnotherTab(app)
  }

  /// From the settings of the profile, which is a tab again.
  @MainActor
  private func changesUnderAnotherTab(_ app: XCUIApplication) {
    app.openSettings("composeButton")
    app.pick("Messages", of: "settings.composeReplaces")
    app.pick("Left", of: "settings.composeSlot")
    app.closeSettings()
    let bar = app.tabBars.firstMatch
    bar.buttons["Profile"].tap()
    app.buttons["profile.settings"].tap()
    XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
    app.openSettings("composeButton")
    app.pick("Mentions", of: "settings.composeReplaces")
    app.pick("Middle", of: "settings.composeSlot")
    app.closeSettings()
    XCTAssertEqual(
      bar.buttons.allElementsBoundByIndex.map(\.label), ["Home", "Messages", "New post", "Search", "Profile"])
    XCTAssertTrue(bar.buttons["Profile"].isSelected)
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].isHittable)
  }

  @MainActor
  private func movesToTheLeft(_ app: XCUIApplication) {
    let floating = app.buttons["home.compose"]
    XCTAssertTrue(floating.waitForExistence(timeout: 20))
    XCTAssertGreaterThan(floating.frame.minX, app.frame.midX)
    XCTAssertLessThan(floating.frame.maxY, app.tabBars.firstMatch.frame.minY)

    app.openSettings("composeButton")
    app.buttons["settings.composeMove"].tap()
    let sample = app.descendants(matching: .any)["compose.spot"]
    XCTAssertTrue(sample.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["compose.putBack"].isEnabled)
    sample.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
      forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)),
      withVelocity: .slow, thenHoldForDuration: 0.3)
    XCTAssertTrue(sample.looks(for: 5) { sample.frame.minX < 20 }, "\(sample.frame)")
    XCTAssertEqual(sample.frame.midY, app.frame.midY, accuracy: 30)
    app.buttons["compose.moved"].tap()
    XCTAssertTrue(sample.waitForNonExistence(timeout: 5))
    app.closeSettings()
    XCTAssertEqual(floating.frame.minX, 12, accuracy: 1)
    XCTAssertEqual(floating.frame.midY, app.frame.midY, accuracy: 50)
    attach(app, "compose-left")
  }

  /// The finger that leaves it is lifted on one of the round buttons: a post begins with a picture, and the draft it
  /// becomes is in the list. Their places are those of `ComposeArc`, on the free side.
  @MainActor
  private func opensItsFan(_ app: XCUIApplication) {
    let button = app.buttons["home.compose"]
    let (text, draft) = (app.descendants(matching: .any)["composer.text"], app.buttons["drafts.draft"])
    func drag(to place: CGVector) {
      let middle = button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      middle.press(
        forDuration: 0.05, thenDragTo: middle.withOffset(place), withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    // Lifted beside all of them.
    drag(to: CGVector(dx: 160, dy: 0))
    XCTAssertFalse(text.waitForExistence(timeout: 1))
    // Of two, the upper one.
    drag(to: CGVector(dx: 47, dy: -93))
    XCTAssertTrue(app.descendants(matching: .any)["composer.picture"].waitForExistence(timeout: 10))
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    // "Drafts", the third of four by now.
    drag(to: CGVector(dx: 90, dy: -52))
    XCTAssertTrue(draft.waitForExistence(timeout: 5))
    draft.tap()
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.descendants(matching: .any)["composer.picture"].exists)
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
  }

  /// In Profile's place, and the post being read does not move for it (TL-1).
  @MainActor
  private func goesIntoTheBar(_ app: XCUIApplication) {
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.7)).press(
      forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)),
      withVelocity: .slow, thenHoldForDuration: 0.3)
    let read = app.cells.containing(NSPredicate(format: "label CONTAINS 'of the account'")).firstMatch
    let place = read.frame.minY
    app.openSettings("composeButton")
    app.buttons["In the tab bar"].tap()
    XCTAssertTrue(app.buttons["settings.composeSlot"].waitForExistence(timeout: 5))
    app.closeSettings()
    XCTAssertTrue(app.buttons["home.compose"].waitForNonExistence(timeout: 5))
    XCTAssertEqual(read.frame.minY, place, accuracy: 1)
    let places = app.tabBars.firstMatch.buttons.allElementsBoundByIndex.map(\.label)
    XCTAssertEqual(places, ["Home", "Mentions", "New post", "Messages", "Search"])
    attach(app, "compose-bar")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
