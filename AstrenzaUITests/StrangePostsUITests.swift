import XCTest

/// Posts with numbers and texts nobody means well with (`FixtureTimeline.strange`): the first and the last second there
/// is, sizes no picture has, one letter with a hundred thousand marks. Each screen that shows posts opens and stays. No
/// network.
final class StrangePostsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testEveryScreenWithPostsBearsThem() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-strange"]
    app.launch()
    let last = post("dated at the last second", in: app)
    XCTAssertTrue(last.waitForExistence(timeout: 30))
    scrollOver(app, "strange")
    for _ in 0..<6 where !last.isHittable { app.swipeDown(velocity: .fast) }

    last.tap()
    XCTAssertTrue(app.staticTexts["post.date"].waitForExistence(timeout: 20))
    attach(app, "strange-post")
    app.navigationBars.buttons.firstMatch.tap()

    // The same with dates in place of ages.
    app.openSettings("display")
    app.pick("Absolute", of: "settings.dateFormat")
    app.closeSettings()
    scrollOver(app, "strange-dates")

    app.tabBars.buttons["Mentions"].tap()
    XCTAssertTrue(post("answering", in: app).waitForExistence(timeout: 20))
    attach(app, "strange-mentions")

    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 20))
    field.tap()
    field.typeText("first second there")
    let first = post("dated at the first second", in: app)
    XCTAssertTrue(first.waitForExistence(timeout: 20))
    attach(app, "strange-search")
    first.tap()
    XCTAssertTrue(app.staticTexts["post.date"].waitForExistence(timeout: 20))
    attach(app, "strange-first-post")

    app.buttons["post.author"].firstMatch.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 20))
    attach(app, "strange-profile")
    for _ in 0..<8 { app.swipeUp(velocity: .fast) }
    attach(app, "strange-profile-end")
    XCTAssertEqual(app.state, .runningForeground)
  }

  @MainActor
  private func scrollOver(_ app: XCUIApplication, _ name: String) {
    attach(app, "\(name)-home")
    for _ in 0..<4 { app.swipeUp(velocity: .fast) }
    attach(app, "\(name)-home-below")
  }

  @MainActor
  private func post(_ text: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
