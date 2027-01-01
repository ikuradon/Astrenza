import XCTest

/// The reactions under an opened post on the synthetic fixture (`account-writer-reactions`, debug builds): the chips, one
/// more emoji and back, and the sheet to choose one. Who it was is in `PostListsUITests`. No network; synthetic people
/// only.
final class PostReactionsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Opens the fixture note people reacted to, from the quote of it in Home, down to its chips.
  @MainActor
  private func open() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-reactions"]
    app.launch()
    let home = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(home.waitForExistence(timeout: 20))
    let quoted = home.buttons.matching(identifier: "row.quote.note").firstMatch
    for _ in 0..<20 {
      if quoted.exists, quoted.frame.minY > app.navigationBars.firstMatch.frame.maxY,
        quoted.frame.maxY < app.buttons["home.compose"].frame.minY - 10
      {
        break
      }
      home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7)).press(
        forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.45)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    quoted.tap()
    let detail = app.descendants(matching: .any)["post.detail"]
    XCTAssertTrue(detail.waitForExistence(timeout: 10), "no post opened")
    let add = app.buttons["reaction.add"]
    for _ in 0..<6 where !(add.exists && add.isHittable) { detail.swipeUp(velocity: .slow) }
    XCTAssertTrue(add.isHittable, "no reactions under the post")
    sleep(1)
    return app
  }

  @MainActor
  private func chip(_ app: XCUIApplication, _ label: String) -> XCUIElement {
    app.buttons.matching(identifier: "reaction.chip").matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  /// A tap reacts with the same emoji, a second one takes only that back, and the sheet adds one of the account's own
  /// and one that is searched for.
  @MainActor
  func testAnEmojiIsAddedAndTakenBack() {
    let app = open()
    // This account mutes one of the twelve.
    XCTAssertTrue(chip(app, "11 people reacted with heart").waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons["post.reposts"].label, "Reposted by 3 people")
    attach(app, "reactions")
    chip(app, "3 people reacted with 🎉").tap()
    let own = chip(app, "4 people reacted with 🎉")
    XCTAssertTrue(own.waitForExistence(timeout: 5))
    XCTAssertTrue(own.isSelected)
    XCTAssertFalse(app.buttons["row.action.react"].firstMatch.isSelected, "another emoji filled the heart")
    attach(app, "reactions-own")
    own.tap()
    XCTAssertTrue(chip(app, "3 people reacted with 🎉").waitForExistence(timeout: 5))

    app.buttons["reaction.add"].tap()
    let fish = app.buttons.matching(NSPredicate(format: "label == 'synthetic_fish'")).firstMatch
    XCTAssertTrue(app.buttons["emoji.close"].waitForExistence(timeout: 5))
    app.buttons.matching(identifier: "emoji.index.entry")["Synthetic sea"].tap()
    XCTAssertTrue(fish.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "reactions-choose")
    fish.tap()
    app.buttons["emoji.close"].tap()
    XCTAssertTrue(chip(app, "1 person reacted with synthetic_fish").waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "reactions-chosen")

    app.buttons["reaction.add"].tap()
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("rocket")
    let rocket = app.buttons.matching(NSPredicate(format: "label == '🚀'")).firstMatch
    XCTAssertTrue(rocket.waitForExistence(timeout: 5))
    // iOS 27 puts the keyboard on the screen away while a test types: the sheet sinks, and rises when it comes back.
    var place = rocket.frame
    var since = Date()
    let end = Date().addingTimeInterval(15)
    while Date() < end && Date().timeIntervalSince(since) < 2.5 {
      if rocket.frame != place { (place, since) = (rocket.frame, Date()) }
      usleep(100_000)
    }
    attach(app, "reactions-search")
    rocket.tap()
    // The sheet stays for the next one, and marks it.
    let marked = expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: rocket)
    wait(for: [marked], timeout: 5)
  }
}
