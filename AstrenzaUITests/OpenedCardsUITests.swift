import XCTest

/// A post with three quotes, four links and two pictures, and one with twelve links (`FixtureTimeline.manyCards`),
/// opened.
final class OpenedCardsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// Every quote and every link has its card, where Home shows one of each. "Show" opens one, and a long press on a card
  /// is the post's, as everywhere else on it.
  @MainActor
  func testAnOpenedPostShowsEveryCard() {
    let app = open(.inEnglish())
    let any = app.descendants(matching: .any)
    XCTAssertTrue(any["row.quote"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "cards-1")

    any["row.quote"].firstMatch.press(forDuration: 1.2)
    XCTAssertTrue(app.buttons["Copy text"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["View details"].waitForNonExistence(timeout: 5))
    sleep(1)
    attach(app, "cards-press")
    // Below the bar with the time, which takes a tap for itself.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
    XCTAssertTrue(app.buttons["Copy text"].waitForNonExistence(timeout: 5))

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

  @MainActor
  func testInTheDarkInJapaneseAndWithLargeText() {
    XCUIDevice.shared.appearance = .dark
    lookOver(open(.inEnglish()), "dark", pages: 3)
    XCUIDevice.shared.appearance = .light
    lookOver(open(.inJapanese()), "japanese", pages: 3)
    lookOver(open(.inJapanese(), size: "AccessibilityL"), "large", pages: 6)
  }

  /// Ten links have a card, and a line says where the others are.
  @MainActor
  func testAPostWithMoreLinksThanCardsSaysSo() {
    for (name, app) in [("english", XCUIApplication.inEnglish()), ("japanese", .inJapanese())] {
      _ = open(app, words: "Every shop on the quay")
      let more = app.staticTexts["post.more.cards"]
      for _ in 0..<6 where !(more.exists && more.isHittable) { scroll(app) }
      XCTAssertTrue(more.waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons.matching(identifier: "row.link").firstMatch.waitForExistence(timeout: 5))
      attach(app, "cards-more-\(name)")
      app.terminate()
    }
  }

  @MainActor
  private func lookOver(_ app: XCUIApplication, _ name: String, pages: Int) {
    attach(app, "cards-\(name)-1")
    for page in 2...pages {
      scroll(app)
      sleep(1)
      attach(app, "cards-\(name)-\(page)")
    }
    app.terminate()
  }

  @MainActor
  private func open(
    _ app: XCUIApplication, words: String = "Three things I read", size: String? = nil
  ) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", "account-cards"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"] }
    app.launch()
    let texts = app.buttons.matching(identifier: "row.text")
    XCTAssertTrue(texts.firstMatch.waitForExistence(timeout: 20))
    let text = texts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    let list = app.descendants(matching: .any)["timeline.list"]
    for _ in 0..<6 where !(text.exists && text.isHittable) { list.swipeUp(velocity: .slow) }
    text.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.05)).tap()
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 10))
    sleep(2)
    return app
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
