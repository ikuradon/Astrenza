import XCTest

/// What the menus of a post open (docs/spec.md, "A post in a list"): its quotes, who reposted it and who reacted, in
/// Home and under the opened post. On the synthetic account. No network; synthetic posts and people only.
final class PostListsUITests: XCTestCase {
  private static let reposted = "A reposted fixture note"

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testTheListsOfAPostOpenFromItsButtons() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-reactions"]
    app.launch()
    XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 20))
    let post = bring(app, Self.reposted)
    quotes(app, of: post)
    menu(app, of: post.buttons["row.action.react"], with: "View reactions", name: "lists-heart-menu")
    app.buttons["View reactions"].tap()
    let person = app.buttons["people.person"].firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    attach(app, "lists-reactions")
    app.buttons["people.close"].tap()
    XCTAssertTrue(person.waitForNonExistence(timeout: 5))

    post.buttons["row.action.more"].tap()
    XCTAssertTrue(app.buttons["View reposts"].waitForExistence(timeout: 5))
    attach(app, "lists-more-menu")
    app.buttons["View reposts"].tap()
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    attach(app, "lists-reposts")
    // Somebody in it opens on the same tab.
    person.tap()
    let profile = app.descendants(matching: .any)["profile.header"]
    XCTAssertTrue(profile.waitForExistence(timeout: 10))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(profile.waitForNonExistence(timeout: 5))

    // A long press on a reaction under the opened post names the first and reacts with nothing; the list has all.
    openReposted(app)
    let hearts = app.buttons.matching(identifier: "reaction.chip")
      .matching(NSPredicate(format: "label == '11 people reacted with heart'")).firstMatch
    hearts.press(forDuration: 1.2)
    let all = app.buttons["Show all 11"]
    XCTAssertTrue(all.waitForExistence(timeout: 5), "no menu")
    attach(app, "lists-reaction-menu")
    all.tap()
    // The sheet opens at half its height, with the newest first.
    let newest = app.buttons.matching(
      NSPredicate(format: "identifier == 'people.person' AND label BEGINSWITH 'Example Person 134'")
    ).firstMatch
    XCTAssertTrue(newest.waitForExistence(timeout: 5))
    app.buttons["people.close"].tap()
    XCTAssertTrue(newest.waitForNonExistence(timeout: 5))
    XCTAssertTrue(hearts.waitForExistence(timeout: 5), "the press reacted")
  }

  // MARK: Steps

  /// From the menu of its repost button, and back.
  @MainActor
  private func quotes(_ app: XCUIApplication, of post: XCUIElement) {
    menu(app, of: post.buttons["row.action.repost"], with: "View reposts", name: "lists-repost-menu")
    app.buttons["View quotes"].tap()
    XCTAssertTrue(app.navigationBars["Quotes"].waitForExistence(timeout: 5))
    let quotes = app.descendants(matching: .any).matching(identifier: "quotes.post")
    XCTAssertTrue(quotes.element(boundBy: 1).waitForExistence(timeout: 5), "not both quotes")
    // The fixture's first question for this post stays unanswered: a tap asks again.
    let end = app.buttons["timeline.end"]
    XCTAssertTrue(end.staticTexts["Some relays did not answer"].exists || end.label.contains("Some relays did not"))
    attach(app, "lists-quotes")
    end.tap()
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'No older posts found'")).firstMatch
        .waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
  }

  /// Scrolls until the post with this text, and what is under it, lies between the bars.
  @MainActor
  private func bring(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    let list = app.descendants(matching: .any)["timeline.list"]
    let bottom = app.buttons["home.compose"].frame.minY - 10
    for _ in 0..<20 where !(row.exists && row.frame.maxY < bottom) {
      list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7)).press(
        forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    XCTAssertTrue(row.waitForExistence(timeout: 5), "no post with \(text)")
    return row
  }

  /// Opens the note people reacted to from Home, down to its chips.
  @MainActor
  private func openReposted(_ app: XCUIApplication) {
    _ = bring(app, Self.reposted)
    app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", Self.reposted)).firstMatch.tap()
    let detail = app.descendants(matching: .any)["post.detail"]
    XCTAssertTrue(detail.waitForExistence(timeout: 10), "no post opened")
    // The last of them.
    let add = app.buttons["reaction.add"]
    for _ in 0..<8 where !(add.exists && add.isHittable) { detail.swipeUp(velocity: .slow) }
    XCTAssertTrue(add.isHittable, "no reactions under the post")
  }

  /// Presses a button long until its menu shows.
  @MainActor
  private func menu(_ app: XCUIApplication, of button: XCUIElement, with entry: String, name: String) {
    button.press(forDuration: 1.2)
    XCTAssertTrue(app.buttons[entry].waitForExistence(timeout: 5), "no menu with \(entry)")
    sleep(1)
    attach(app, name)
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
