import XCTest

/// A post's row on the synthetic fixture (docs/spec.md, "A post in a list"; `-AstrenzaAccountFixture account`, debug
/// builds, synthetic posts only): what a tap in its text opens, the fold, the cover and the action buttons.
final class PostRowUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  /// Scrolls Home down until `element` is wholly between the bars.
  @MainActor
  private func show(_ element: XCUIElement, in app: XCUIApplication) {
    let list = app.descendants(matching: .any)["timeline.list"]
    let top = app.navigationBars.firstMatch.frame.maxY
    let bottom = app.tabBars.firstMatch.frame.minY - 10
    for _ in 0..<15 {
      if element.exists, element.frame.minY > top, element.frame.maxY < bottom { return }
      list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7)).press(
        forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.45)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    XCTFail("\(element) never showed")
  }

  @MainActor
  private func attach(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// The links of a text take their own taps, though the text is a button.
  @MainActor
  func testAMentionOpensTheProfileAndALinkTheBrowser() {
    let app = launch()
    let mention = app.links["@Example Author 5"]
    show(mention, in: app)
    attach("post-links")
    mention.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Example Author 5"].firstMatch.waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()

    let link = app.links.matching(NSPredicate(format: "label BEGINSWITH %@", "example.com/")).firstMatch
    show(link, in: app)
    link.tap()
    let browser = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    XCTAssertTrue(browser.wait(for: .runningForeground, timeout: 10), "the link did not open the browser")
    app.activate()
  }

  @MainActor
  func testALongTextFoldsAndACoverShowsItsPostOnATap() {
    let app = launch()
    let more = app.staticTexts["Read more"].firstMatch
    show(more, in: app)
    attach("post-folded")
    let cover = app.buttons["row.reveal"].firstMatch
    show(cover, in: app)
    attach("post-covered")
    let hidden = app.staticTexts["The fixture note under the content warning."]
    XCTAssertFalse(hidden.exists)
    cover.tap()
    XCTAssertTrue(hidden.waitForExistence(timeout: 5))
    attach("post-revealed")
  }

  /// All five are there. Only the zap is not available yet (`PostActionsUITests` taps the others).
  @MainActor
  func testTheActionButtonsShow() {
    let app = launch()
    for label in ["Reply", "Repost", "React", "Zap", "Share"] {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 5), label)
      XCTAssertEqual(button.isEnabled, label != "Zap", label)
      XCTAssertGreaterThanOrEqual(button.frame.height, 32, label)
    }
    attach("post-actions")
  }
}
