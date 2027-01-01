import XCTest

/// The page over the app (docs/spec.md, "Links") on synthetic accounts, with pages this device serves itself.
/// `PostRowUITests` checks that Home stands as it was when a page is closed, `SignerUITests` that a sheet does.
final class WebPageUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// A swipe from the left edge goes back while there is a page to go back to, and closes at the first one.
  @MainActor
  func testASwipeGoesBackAPageAndClosesAtTheFirst() throws {
    let pages = try LocalPages()
    addTeardownBlock { pages.stop() }
    let address = try pages.start()
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer", "-appearance", "dark"]
    app.launch()
    XCTAssertTrue(app.buttons["home.compose"].waitForExistence(timeout: 10))
    app.buttons["home.compose"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    text.typeText("Two pages: \(address)")
    app.buttons["composer.post"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    let link = app.links.matching(NSPredicate(format: "label BEGINSWITH '127.0.0.1'")).firstMatch
    XCTAssertTrue(link.waitForExistence(timeout: 5))
    let place = link.frame
    link.tap()

    let bar = app.descendants(matching: .any)["TopBrowserBar"].firstMatch
    let (first, second) = (words("The first page", in: app), words("The second page", in: app))
    XCTAssertTrue(first.waitForExistence(timeout: 20))
    attach("web-page-first")
    // By its place: a tap on the element does not get to the page's process.
    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(second.waitForExistence(timeout: 10))
    attach("web-page-second")
    try PullFinger(app: app).flickFromEdge()
    XCTAssertTrue(first.waitForExistence(timeout: 10), "the swipe did not go back")
    XCTAssertTrue(bar.exists, "the swipe closed the page at its second one")
    app.swipeFromEdge()
    XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "the swipe did not close the page")
    XCTAssertEqual(link.frame, place)
    attach("web-page-closed")
  }

  @MainActor
  private func words(_ words: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", words)).firstMatch
  }

  @MainActor
  private func attach(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    (attachment.name, attachment.lifetime) = (name, .keepAlways)
    add(attachment)
  }
}
