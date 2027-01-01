import XCTest

/// A post in a list (docs/spec.md, "A post in a list") and the button to write one, on a synthetic account that writes,
/// beside a second one that does (`FixtureTimeline.rows`). No network.
final class PostRowsUITests: XCTestCase {
  private static let new = "Rows: a new post."
  private static let elsewhere = "Rows: a post by somebody with long names."

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-rows"]
    app.launch()
    XCTAssertTrue(row(app, Self.new).waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// The name lines' button reads them out.
  @MainActor
  private func says(_ post: XCUIElement, _ text: String) {
    let name = post.buttons["row.name"]
    let said = expectation(for: NSPredicate(format: "label CONTAINS %@", text), evaluatedWith: name)
    XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 10), .completed, name.label)
  }

  /// Each button's long press offers what belongs to it, another account's reaction among it. The name lines above them
  /// say where an address points, and the sheet of a zap that no app opens its invoice.
  @MainActor
  func testALongPressOnAButtonIsAboutThatButton() {
    let app = launch()
    let post = row(app, Self.new)
    says(post, "haru@example.com, The address points to this account")
    says(row(app, Self.elsewhere), "The address does not point to this account")
    let heart = post.buttons["row.action.react"]
    heart.press(forDuration: 1)
    let other = app.buttons["React from Second Example"]
    XCTAssertTrue(other.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Copy text"].waitForNonExistence(timeout: 5), "it is the whole post's menu")
    attach(app, "press-react")
    other.tap()
    XCTAssertTrue(other.waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
    XCTAssertFalse(heart.isSelected, "the reaction is the shown account's")

    let party = app.buttons.matching(NSPredicate(format: "identifier == 'emoji.choice' AND label == '🎉'")).firstMatch
    for isGiven in [false, true] {
      heart.press(forDuration: 1)
      app.buttons["Choose an emoji"].tap()
      XCTAssertTrue(party.waitForExistence(timeout: 5))
      XCTAssertEqual(party.isSelected, isGiven, "the sheet marks what was reacted with")
      attach(app, "press-emoji-\(isGiven)")
      // The sheet stays for the next emoji.
      if !isGiven { party.tap() }
      app.buttons["emoji.close"].tap()
      XCTAssertTrue(party.waitForNonExistence(timeout: 5))
    }
    XCTAssertFalse(heart.isSelected, "another emoji filled the heart")

    post.buttons["row.action.zap"].press(forDuration: 1)
    XCTAssertTrue(app.buttons["1,000 sats"].waitForExistence(timeout: 5))
    attach(app, "press-zap")
    app.buttons["1,000 sats"].tap()
    let send = app.buttons["zap.send"]
    XCTAssertTrue(send.waitForExistence(timeout: 10))
    XCTAssertTrue(send.label.contains("1,000 sats"), send.label)
    send.tap()
    let open = app.buttons["zap.openWallet"]
    XCTAssertTrue(open.waitForExistence(timeout: 10))
    open.tap()
    XCTAssertTrue(app.descendants(matching: .any)["zap.opensNothing"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "zap-invoice")
    app.buttons["zap.close"].tap()
    XCTAssertTrue(open.waitForNonExistence(timeout: 5))

    post.buttons["row.action.reply"].press(forDuration: 1)
    app.buttons["Reply from Second Example"].tap()
    XCTAssertTrue(app.navigationBars["Reply from Second Example"].waitForExistence(timeout: 5))
    attach(app, "reply-from-another")
  }

  /// One button, at one place, wherever posts are listed.
  @MainActor
  func testTheComposeButtonStandsAtTheSamePlaceEverywhere() {
    let app = launch()
    let home = app.buttons["home.compose"]
    XCTAssertTrue(home.waitForExistence(timeout: 5))
    let place = home.frame
    let other = app.buttons["list.compose"]
    row(app, Self.new).buttons["row.name"].tap()
    XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(other.waitForExistence(timeout: 5))
    XCTAssertEqual(other.frame, place, "on a profile")
    attach(app, "compose-profile")
    app.tabBars.buttons["Mentions"].tap()
    XCTAssertTrue(other.waitForExistence(timeout: 5))
    XCTAssertEqual(other.frame, place, "on Mentions")
    attach(app, "compose-mentions")
    other.tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.text"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
