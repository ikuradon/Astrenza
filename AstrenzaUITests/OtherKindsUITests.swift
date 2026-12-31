import XCTest

/// Posts that quote, answer and repost what is no note (`FixtureTimeline.otherKinds`): a picture post, one under a
/// warning, a comment and a poll. No network.
final class OtherKindsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func launch(_ app: XCUIApplication = .inEnglish(), size: String? = nil) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", "account-kinds", "-developerMode", "<true/>"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"] }
    app.launch()
    XCTAssertTrue(element(app, "The harbour at night").waitForExistence(timeout: 20))
    sleep(1)
    return app
  }

  @MainActor
  private func element(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Down Home by a part of the screen, by the list's edge: a picture under the finger would open.
  @MainActor
  private func scroll(_ app: XCUIApplication) {
    let home = app.descendants(matching: .any)["timeline.list"]
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.75)).press(
      forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.35)),
      withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  /// Until `element` is where a finger reaches it, away from the bars.
  @MainActor
  private func show(_ element: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<12 {
      let middle = element.exists ? element.frame.midY / app.frame.height : 1
      if middle > 0.2, middle < 0.75 { return }
      scroll(app)
    }
    XCTFail("\(element) never showed")
  }

  @MainActor
  func testAPicturePostAndACommentAreReadInTheirCardsAndOnTheirPages() {
    let app = launch()
    attach(app, "kinds-home-1")
    // The page of a picture post is that of any post, and says at the tap that no answer to it can be written yet.
    element(app, "Forty lamps and one ferry").tap()
    let opened = app.descendants(matching: .any)["post.opened"]
    XCTAssertTrue(opened.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "I was on that ferry!").waitForExistence(timeout: 10), "the reply under it")
    sleep(1)
    attach(app, "kinds-picture-post")
    app.navigationBars.buttons.firstMatch.tap()

    let answer = element(app, "The third one from the left")
    show(answer, in: app)
    attach(app, "kinds-home-2")
    // It answers a comment, which is about the picture post: both stand above it.
    answer.tap()
    XCTAssertTrue(opened.waitForExistence(timeout: 10))
    sleep(1)
    app.swipeDown()
    XCTAssertTrue(element(app, "Which quay is that?").waitForExistence(timeout: 10))
    attach(app, "kinds-conversation")
    app.swipeDown()
    XCTAssertTrue(element(app, "The harbour at night").waitForExistence(timeout: 10))
    attach(app, "kinds-conversation-start")
  }

  /// The menu of a post that quotes a poll shows both events, and a repost of one has a menu for it.
  @MainActor
  func testAPollIsALineWhoseEventCanBeRead() {
    let app = launch()
    let quoting = element(app, "Who still remembers this one?")
    show(quoting, in: app)
    sleep(1)
    attach(app, "kinds-unsupported")
    let entry = app.buttons["Show event"]
    for (row, name) in [(quoting, "quote"), (element(app, "Example Author 8"), "repost")] {
      show(row, in: app)
      // Beside the names and the text, which take their own taps.
      let height = app.frame.height
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: (row.frame.maxY + 40) / height)).press(forDuration: 1)
      XCTAssertTrue(entry.waitForExistence(timeout: 5), name)
      attach(app, "kinds-menu-\(name)")
      entry.tap()
      let json = app.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS '1068'")).firstMatch
      for _ in 0..<4 where !json.exists { app.swipeUp() }
      XCTAssertTrue(json.exists, "the poll's event of the \(name)")
      attach(app, "kinds-event-\(name)")
      app.buttons["event.done"].tap()
    }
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
    for page in 1...4 {
      attach(app, "kinds-\(name)-\(page)")
      scroll(app)
      scroll(app)
      sleep(1)
    }
  }
}
