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

    // "@" leaves what people wrote.
    let shown = app.segmentedControls["mentions.shown"]
    shown.buttons.element(boundBy: 1).tap()
    XCTAssertTrue(author.waitForNonExistence(timeout: 5))
    XCTAssertTrue(reply.exists)
    shown.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(author.waitForExistence(timeout: 5))
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
