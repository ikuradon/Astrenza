import XCTest

/// Posts that quote, answer and repost an article (`FixtureTimeline.articles`), and its page. No network: the article
/// itself is a page on the web, so nothing here opens it.
final class ArticleUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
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

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-articles"]
    app.launch()
    XCTAssertTrue(title(app).waitForExistence(timeout: 20))
    sleep(1)
    return app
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
