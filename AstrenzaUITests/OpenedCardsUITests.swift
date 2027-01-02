import XCTest

/// A post with three quotes, four links and two pictures (`FixtureTimeline.manyCards`), opened.
final class OpenedCardsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// Every quote and every link has its card, where Home shows one of each. "Show" opens one, and a long press on a card
  /// is the post's, as everywhere else on it.
  @MainActor
  func testAnOpenedPostShowsEveryCard() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-cards"]
    app.launch()
    let text = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Three things I read'"))
      .matching(identifier: "row.text").firstMatch
    XCTAssertTrue(text.waitForExistence(timeout: 20))
    let list = app.descendants(matching: .any)["timeline.list"]
    for _ in 0..<6 where !text.isHittable { list.swipeUp(velocity: .slow) }
    text.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.05)).tap()
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 10))
    sleep(2)
    let any = app.descendants(matching: .any)
    XCTAssertTrue(any["row.quote"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "cards-1")

    opensTheLiftedQuote(app)
    let show = app.buttons["row.quote.reveal"]
    for _ in 0..<4 where !show.isHittable { scroll(app) }
    attach(app, "cards-2")
    let before = app.staticTexts["And this one, if you are not afraid of heights:"]
    let place = before.frame.minY
    show.tap()
    XCTAssertTrue(app.buttons["From up here the harbour is a plate of lamps."].waitForExistence(timeout: 5))
    XCTAssertEqual(before.frame.minY, place, accuracy: 0.5, "the words above the card moved")

    var links: Set<String> = []
    for page in 3...6 {
      for link in app.buttons.matching(identifier: "row.link").allElementsBoundByIndex where link.exists {
        links.insert(String(link.label.prefix(20)))
      }
      sleep(1)
      attach(app, "cards-\(page)")
      if any["post.opened.foot"].exists, any["post.opened.foot"].isHittable { break }
      scroll(app)
    }
    XCTAssertEqual(links.count, 4, "\(links)")
    XCTAssertTrue(any["post.opened.foot"].buttons["row.action.reply"].waitForExistence(timeout: 5))
    // The answer under it has the one card of a row.
    scroll(app)
    sleep(1)
    attach(app, "cards-answer")
  }

  /// The quote has a menu like the post, and a tap on what was lifted opens the quoted post.
  @MainActor
  private func opensTheLiftedQuote(_ app: XCUIApplication) {
    let any = app.descendants(matching: .any)
    any["row.quote"].firstMatch.press(forDuration: 1.2)
    XCTAssertTrue(app.buttons["Copy text"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["View details"].waitForNonExistence(timeout: 5))
    sleep(1)
    attach(app, "cards-press")
    // The quote has a row of its own, so it is the quoted post that opens.
    let lifted = app.buttons["Copy text"].frame.minY
    let card = any["row.quote"].firstMatch.frame
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: card.midX, dy: min(card.midY, lifted - 60)))
      .tap()
    XCTAssertTrue(app.buttons["Copy text"].waitForNonExistence(timeout: 5))
    let title = any["post.opened"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "cards-press-opened")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(any["row.quote"].firstMatch.waitForExistence(timeout: 5))
  }

  /// By the edge: a card under the finger would open.
  @MainActor
  private func scroll(_ app: XCUIApplication) {
    let list = app.descendants(matching: .any)["post.detail"]
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.8)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.25)),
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
