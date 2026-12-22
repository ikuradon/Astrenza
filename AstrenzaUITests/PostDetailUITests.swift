import XCTest

/// A post's detail on the synthetic fixture (`-AstrenzaAccountFixture account`, debug builds): opened from Home, its
/// conversation around it, another post opened from there, and back. No network; synthetic posts only.
final class PostDetailUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor
  private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  func testAPostOpensFromHomeWithItsConversationAndGoesBack() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    app.launch()
    let home = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(home.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    let bar = app.navigationBars.firstMatch.frame.maxY
    let tabs = app.tabBars.firstMatch.frame.minY
    // The quote card draws the fixture note a conversation is around.
    let quoted = home.buttons.matching(identifier: "row.quote.note").firstMatch
    for _ in 0..<6 where !(quoted.exists && quoted.frame.minY > bar && quoted.frame.maxY < tabs) {
      home.swipeUp(velocity: .slow)
    }
    let before = quoted.frame.minY
    attach(app, "home")
    quoted.tap()

    // It opens at the top edge, the post it answers above it, the first reply below.
    let post = app.descendants(matching: .any)["post.opened"]
    XCTAssertTrue(post.waitForExistence(timeout: 10), "no post opened")
    sleep(1)
    attach(app, "post")
    XCTAssertEqual(post.frame.minY, app.navigationBars.firstMatch.frame.maxY, accuracy: 2, "the post is not on top")
    XCTAssertTrue(app.descendants(matching: .any)["post.date"].exists)
    let detail = app.descendants(matching: .any)["post.detail"]
    detail.swipeDown(velocity: .slow)
    XCTAssertTrue(element(app, containing: "A synthetic question that starts").isHittable, "no parent above the post")
    attach(app, "post-parents")
    detail.swipeUp(velocity: .slow)

    // A reply opens its own detail, with all of its text.
    let reply = element(app, containing: "A long synthetic reply")
    XCTAssertTrue(reply.waitForExistence(timeout: 5))
    reply.tap()
    let inFull = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == 'post.opened'")
    ).allElementsBoundByIndex.last { $0.isHittable }
    XCTAssertNotNil(inFull)
    sleep(1)
    attach(app, "reply")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    sleep(1)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(home.waitForExistence(timeout: 10))
    XCTAssertEqual(quoted.frame.minY, before, accuracy: 1, "Home moved")
  }
}
