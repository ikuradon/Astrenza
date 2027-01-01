import XCTest

/// Posts that quote, answer and repost an article (`FixtureTimeline.articles`), and its page. No network: the article
/// itself is a page on the web, so nothing here opens it.
final class ArticleUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// Its author changed it since the card's version was stored: the page gets the newer one, and so does the card.
  @MainActor
  func testAnArticleShowsInItsCardAndOnAPageOfItsOwn() {
    let app = launch()
    attach(app, "article-home-1")
    title(app).tap()
    let opened = app.descendants(matching: .any)["post.opened"]
    XCTAssertTrue(opened.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "second edition").waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Read the article"].isHittable)
    sleep(1)
    attach(app, "article-page")
    app.swipeUp()
    XCTAssertTrue(element(app, "Lamp twelve has been dark").waitForExistence(timeout: 10), "the answer under it")
    attach(app, "article-page-answers")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(element(app, "second edition").waitForExistence(timeout: 10), "in the card")
    for page in 2...4 {
      scroll(app)
      sleep(1)
      attach(app, "article-home-\(page)")
    }
  }

  /// The page took the newer version: a tap on an emoji reacts to that one, and a second tap takes it back. Hidden, the
  /// article is hidden in the cards too.
  @MainActor
  func testAnArticleThatWasChangedIsReactedToAndHidden() {
    let app = launch(fixture: "account-writer-articles")
    title(app).tap()
    XCTAssertTrue(element(app, "second edition").waitForExistence(timeout: 10))
    let add = app.buttons["reaction.add"]
    for _ in 0..<4 where !(add.exists && add.isHittable) { app.swipeUp(velocity: .slow) }
    chip(app, "1 person reacted with 🎉").tap()
    let own = chip(app, "2 people reacted with 🎉")
    XCTAssertTrue(own.waitForExistence(timeout: 5))
    XCTAssertTrue(own.isSelected)
    sleep(1)
    attach(app, "article-reacted")
    own.tap()
    XCTAssertTrue(chip(app, "1 person reacted with 🎉").waitForExistence(timeout: 5))
    app.descendants(matching: .any)["post.opened"].buttons["row.action.more"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Hide post"].waitForExistence(timeout: 5))
    app.buttons["Hide post"].tap()
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(element(app, "Muted").waitForExistence(timeout: 10))
    sleep(1)
    attach(app, "article-hidden")
    app.openSettings("mutes")
    let hidden = app.descendants(matching: .any).matching(identifier: "mutes.hidden").firstMatch
    XCTAssertTrue(hidden.waitForExistence(timeout: 5))
    XCTAssertTrue(hidden.label.contains("second edition"), hidden.label)
    attach(app, "article-hidden-settings")
  }

  @MainActor
  func testInTheDarkInJapaneseAndWithLargeText() {
    XCUIDevice.shared.appearance = .dark
    lookOver(launch(), "dark")
    XCUIDevice.shared.appearance = .light
    lookOver(launch(.inJapanese()), "japanese")
    lookOver(launch(.inJapanese(), size: "AccessibilityL"), "large")
  }

  @MainActor
  private func lookOver(_ app: XCUIApplication, _ name: String) {
    attach(app, "article-\(name)-home")
    title(app).tap()
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 10))
    sleep(2)
    attach(app, "article-\(name)-page")
    app.swipeUp()
    sleep(1)
    attach(app, "article-\(name)-page-end")
  }

  @MainActor
  private func launch(
    _ app: XCUIApplication = .inEnglish(), fixture: String = "account-articles", size: String? = nil
  ) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"] }
    app.launch()
    XCTAssertTrue(title(app).waitForExistence(timeout: 20))
    sleep(1)
    return app
  }

  @MainActor
  private func chip(_ app: XCUIApplication, _ label: String) -> XCUIElement {
    app.buttons.matching(identifier: "reaction.chip").matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  @MainActor
  private func title(_ app: XCUIApplication) -> XCUIElement { element(app, "Counting the lamps of the harbour") }

  @MainActor
  private func element(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// Down Home by its edge: a card under the finger would open.
  @MainActor
  private func scroll(_ app: XCUIApplication) {
    let home = app.descendants(matching: .any)["timeline.list"]
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.8)).press(
      forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2)),
      withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
