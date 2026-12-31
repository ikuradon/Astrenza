import XCTest

/// Posts with a quote at the start, in the middle and at the end of their text (`FixtureTimeline.quotesInText`), in Home
/// and opened.
final class QuotePlaceUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// The card stands between the words, in Home and on the post's page, where the whole text shows. VoiceOver reads the
  /// words as one text.
  @MainActor
  func testAQuoteStandsBetweenTheWordsAroundIt() {
    let app = launch()
    let sentence = "Somebody wrote"
    XCTAssertTrue(
      app.buttons["row.text"].firstMatch.label.hasSuffix("and I ran all the way down for nothing."),
      app.buttons["row.text"].firstMatch.label)
    attach(app, "quotes-home-1")
    expectCardBetweenWords(app)
    text(app, sentence).tap()
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 10))
    sleep(1)
    attach(app, "quotes-opened-short")
    expectCardBetweenWords(app)
    app.navigationBars.buttons.firstMatch.tap()

    // Four lines, the card, six lines and "Read more", which opens the post with all of it.
    let more = app.buttons["Read more"].firstMatch
    for _ in 0..<4 where !more.isHittable { scroll(app) }
    sleep(1)
    attach(app, "quotes-home-2")
    more.tap()
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 10))
    sleep(1)
    attach(app, "quotes-opened-long")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(more.waitForExistence(timeout: 10))
    for page in 3...5 {
      scroll(app)
      sleep(1)
      attach(app, "quotes-home-\(page)")
    }
  }

  /// The second half is there on the screen; only VoiceOver has it with the first.
  @MainActor
  private func expectCardBetweenWords(_ app: XCUIApplication) {
    let any = app.descendants(matching: .any)
    let card = any["row.quote"].firstMatch.frame
    let first = any.matching(identifier: "row.text").matching(
      NSPredicate(format: "label BEGINSWITH 'Somebody wrote'")
    ).firstMatch.frame
    let second = any.matching(NSPredicate(format: "label BEGINSWITH 'and I ran'")).firstMatch.frame
    XCTAssertTrue(first.maxY <= card.minY && card.maxY <= second.minY, "\(first), \(card), \(second)")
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
    attach(app, "quotes-\(name)-1")
    for page in 2...3 {
      scroll(app)
      sleep(1)
      attach(app, "quotes-\(name)-\(page)")
    }
  }

  @MainActor
  private func launch(_ app: XCUIApplication = .inEnglish(), size: String? = nil) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", "account-quotes"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"] }
    app.launch()
    XCTAssertTrue(text(app, "Somebody wrote").waitForExistence(timeout: 20))
    sleep(1)
    return app
  }

  @MainActor
  private func text(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.buttons.matching(identifier: "row.text").matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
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
