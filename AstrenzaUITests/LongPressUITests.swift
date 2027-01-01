import XCTest

/// The cards and menus of a long press (docs/spec.md, "Long press") on the synthetic accounts. No network.
final class LongPressUITests: XCTestCase {
  private static let post = "Rows: a new post."

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testTheMenuOfAPictureWorks() {
    let app = launch()
    avatar(app).press(forDuration: 1.2)
    let (follow, unfollow) = (app.buttons["Follow"], app.buttons["Unfollow"])
    for entry in ["Mention", "Mute @Haru Example", "Add to a list", "Open profile", "Share", "Follow"] {
      XCTAssertTrue(app.buttons[entry].waitForExistence(timeout: 5), "no \(entry)")
    }
    attach(app, "press-person")
    follow.tap()
    XCTAssertTrue(follow.waitForNonExistence(timeout: 5))
    // The relays are asked for the newest list first.
    sleep(1)
    avatar(app).press(forDuration: 1.2)
    XCTAssertTrue(unfollow.waitForExistence(timeout: 5))
    unfollow.tap()
    let question = app.alerts["Unfollow @Haru Example?"]
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    attach(app, "press-unfollow")
    question.buttons["Cancel"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 5))

    avatar(app).press(forDuration: 1.2)
    app.buttons["Mute @Haru Example"].tap()
    XCTAssertTrue(app.buttons["For 6 hours"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "press-mute-times")
    app.buttons["For 6 hours"].tap()
    XCTAssertTrue(app.buttons["For 6 hours"].waitForNonExistence(timeout: 5))
    avatar(app).press(forDuration: 1.2)
    XCTAssertTrue(app.buttons["Pause the mute"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "press-muted")
    // The pictures in the list have the same name; the menu comes first.
    app.buttons["Open profile"].firstMatch.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
  }

  /// A list SwiftUI draws has one menu for a row: the whole post's, on whatever the finger rests. The other account of the
  /// device answers from there too.
  @MainActor
  func testAPostOfTheSearchHasItsWholeMenuEverywhere() {
    let app = launch()
    let post = search(app)
    for place in ["row.avatar", "row.action.react"] {
      post.buttons[place].press(forDuration: 1.2)
      XCTAssertTrue(app.buttons["Copy text"].waitForExistence(timeout: 5), place)
      sleep(1)
      attach(app, "press-search-\(place)")
      // Below the bar with the time, which takes a tap for itself.
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
      XCTAssertTrue(app.buttons["Copy text"].waitForNonExistence(timeout: 5))
    }
    // A tap on the lifted post opens it, and does not do what the button under it does.
    let heart = post.buttons["row.action.react"]
    heart.press(forDuration: 1.2)
    let first = app.buttons.matching(NSPredicate(format: "label == 'Reply' AND identifier != 'row.action.reply'"))
      .firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    sleep(1)
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: first.frame.minY - 60))
      .tap()
    XCTAssertTrue(app.descendants(matching: .any)["post.detail"].waitForExistence(timeout: 10), "it opens nothing")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(heart.waitForExistence(timeout: 10))
    XCTAssertFalse(heart.isSelected, "a tap on the lifted post reacted")
    post.buttons["row.action.reply"].press(forDuration: 1.2)
    app.buttons["From another account"].tap()
    let reply = app.buttons["Reply from Second Example"]
    XCTAssertTrue(reply.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Repost from Second Example"].exists && app.buttons["React from Second Example"].exists)
    sleep(1)
    attach(app, "press-search-others")
    reply.tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.text"].waitForExistence(timeout: 10))
    attach(app, "press-search-others-reply")
  }

  // MARK: Steps

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-rows"]
    app.launch()
    XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 20))
    return app
  }

  /// The first post the search finds.
  @MainActor
  private func search(_ app: XCUIApplication) -> XCUIElement {
    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("new post")
    let post = app.descendants(matching: .any)["search.post"].firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 10))
    return post
  }

  /// Haru's.
  @MainActor
  private func avatar(_ app: XCUIApplication) -> XCUIElement {
    let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", Self.post)).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    return row.buttons["row.avatar"].firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
