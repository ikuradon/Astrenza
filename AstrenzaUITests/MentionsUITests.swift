import XCTest

/// The Mentions tab (docs/spec.md, "Mentions") on the synthetic account, which five people wrote to or reacted to since
/// it was last read (`FixtureTimeline.mentions`). No network.
final class MentionsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testTheBadgeCountsUntilTheTabOpensAndEveryRowLeadsOn() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    app.launch()
    let tab = app.tabBars.buttons["Mentions"]
    XCTAssertTrue(tab.waitForExistence(timeout: 10))
    let isNew = NSPredicate(format: "value CONTAINS '5'")
    XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: isNew, evaluatedWith: tab)], timeout: 10), .completed)
    attach(app, "mentions-badge")

    tab.tap()
    let reply = app.cells.containing(NSPredicate(format: "label CONTAINS 'A synthetic reply to the account.'"))
      .firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 5))
    let isRead = NSPredicate(format: "NOT (value CONTAINS '5')")
    XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: isRead, evaluatedWith: tab)], timeout: 5), .completed)
    attach(app, "mentions")

    // A reaction leads to the account's post, on this tab.
    app.descendants(matching: .any)["row.quote.note"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Post"].waitForExistence(timeout: 5))
    attach(app, "mentions-post")
    app.navigationBars.buttons.firstMatch.tap()
    // Its sentence leads to whoever it was.
    let author = app.buttons["row.activity.author"].firstMatch
    XCTAssertTrue(author.waitForExistence(timeout: 5))
    XCTAssertEqual(author.label, "Example Person 131 liked your post")
    author.tap()
    XCTAssertTrue(app.staticTexts["Example Person 131"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(reply.waitForExistence(timeout: 5))
  }

  /// With the emoji's pictures and the post's.
  @MainActor
  private func open(_ app: XCUIApplication, tab: String = "Mentions") -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", "account-reactions"]
    app.launch()
    XCTAssertTrue(app.tabBars.buttons[tab].waitForExistence(timeout: 10))
    app.tabBars.buttons[tab].tap()
    XCTAssertTrue(app.buttons["row.activity.author"].firstMatch.waitForExistence(timeout: 10))
    return app
  }

  /// Pictures of the list, from its top on.
  @MainActor
  private func lookOver(_ app: XCUIApplication, _ name: String) {
    for page in 1...4 {
      sleep(1)
      attach(app, "\(name)-\(page)")
      app.swipeUp(velocity: .slow)
    }
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
