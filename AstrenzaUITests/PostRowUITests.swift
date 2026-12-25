import XCTest

/// A post's row on the synthetic fixture (docs/spec.md, "A post in a list"; `-AstrenzaAccountFixture account`, debug
/// builds, synthetic posts only): what a tap in its text opens, the fold, the cover and the action buttons.
final class PostRowUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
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

  /// The links of a text take their own taps, though the text is a button. A page opens over the app, and Home stands as
  /// before when it is closed; the menu of a long press has the other way, and the settings change the two.
  @MainActor
  func testAMentionOpensTheProfileAndALinkItsPage() {
    let app = launch()
    let mention = app.links["@Example Author 5"]
    show(mention, in: app)
    attach("post-links")
    mention.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Example Author 5"].firstMatch.waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()

    let link = app.links.matching(NSPredicate(format: "label BEGINSWITH %@", "news.example.com/")).firstMatch
    show(link, in: app)
    let place = link.frame
    link.tap()
    // iOS draws the page's bar, in the language of the phone and not the app's: its first button closes it.
    let bar = app.descendants(matching: .any)["TopBrowserBar"].firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout: 10), "the page did not open over the app")
    attach("post-link-page")
    // By its place: the page is another process's, and a tap on the element does not get there. One while the page still
    // comes in does nothing.
    let cross = bar.buttons.firstMatch.frame
    let corner = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
    for _ in 0..<3 where bar.exists {
      corner.withOffset(CGVector(dx: cross.midX, dy: cross.midY)).tap()
      _ = bar.waitForNonExistence(timeout: 3)
    }
    XCTAssertFalse(bar.exists, "the page does not close")
    XCTAssertEqual(link.frame, place)

    // Under the picture of its author: iOS has a menu of its own for a link.
    corner.withOffset(CGVector(dx: 36, dy: place.midY)).press(forDuration: 1)
    XCTAssertTrue(app.buttons["Open link in browser"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Copy link"].exists)
    attach("post-link-menu")
    app.closeMenu(with: "Copy link")
    app.openSettings("links")
    app.buttons["settings.linkPlace"].tap()
    app.buttons["In the default browser"].tap()
    app.closeSettings()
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

  /// All six are there (`PostActionsUITests`, `PostRowsUITests` and `ZapUITests` tap them).
  @MainActor
  func testTheActionButtonsShow() {
    let app = launch()
    for label in ["Reply", "Repost", "React", "Zap", "Share", "More"] {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 5), label)
      XCTAssertTrue(button.isEnabled, label)
      XCTAssertGreaterThanOrEqual(button.frame.height, 32, label)
    }
    attach("post-actions")
  }
}
