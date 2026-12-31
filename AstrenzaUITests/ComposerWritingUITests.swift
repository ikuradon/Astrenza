import XCTest

/// Protected posts (docs/spec.md, "Protected posts"), on the fixture account that writes. No network.
final class ComposerWritingUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run {
      XCUIDevice.shared.appearance = .light
      XCUIDevice.shared.orientation = .portrait
    }
  }

  @MainActor
  private func launch(_ app: XCUIApplication, size: String = "L") -> XCUIApplication {
    app.launchArguments += [
      "-AstrenzaAccountFixture", "account-writer-composer", "-UIPreferredContentSizeCategoryName",
      "UICTContentSizeCategory\(size)", "-AutomaticMinimizationEnabled", "NO",
    ]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func compose(_ app: XCUIApplication, with button: XCUIElement? = nil) -> XCUIElement {
    (button ?? app.buttons["home.compose"]).tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    sleep(1)
    return text
  }

  /// Typing hides it, and what it comes over at the next touch would be missed.
  @MainActor
  private func showKeyboard(_ app: XCUIApplication, _ text: XCUIElement) {
    text.tap()
    XCTAssertTrue(app.keyboards.keys.firstMatch.waitForExistence(timeout: 5))
    sleep(1)
  }

  /// The post is protected, which the composer says; then nobody reposts it, and every place says why.
  @MainActor
  func testAProtectedPost() {
    for (name, app) in [("english", XCUIApplication.inEnglish()), ("japanese", .inJapanese())] {
      XCUIDevice.shared.appearance = name == "japanese" ? .dark : .light
      let app = launch(app)
      let text = compose(app)
      text.typeText("for my own relays")
      showKeyboard(app, text)
      app.buttons["composer.menu"].tap()
      let words = name == "english" ? "Protect this post" : "この投稿を保護"
      let protect = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
      XCTAssertTrue(protect.waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "protect-\(name)-menu")
      protect.tap()
      XCTAssertTrue(app.descendants(matching: .any)["composer.protected"].waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "protect-\(name)-composer")
      app.buttons["composer.post"].tap()
      XCTAssertTrue(text.waitForNonExistence(timeout: 5))

      let row = app.cells.containing(NSPredicate(format: "label CONTAINS 'for my own relays'")).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 5))
      XCTAssertTrue(row.descendants(matching: .any)["row.protected"].exists)
      sleep(1)
      attach(app, "protect-\(name)-row")
      row.buttons["row.action.repost"].tap()
      let quote = app.buttons[name == "english" ? "Quote" : "引用"]
      XCTAssertTrue(quote.waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons[name == "english" ? "Repost" : "リポスト"].isHittable)
      sleep(1)
      attach(app, "protect-\(name)-repost")
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
      XCTAssertTrue(quote.waitForNonExistence(timeout: 5))
      row.buttons["row.action.repost"].press(forDuration: 1)
      sleep(2)
      attach(app, "protect-\(name)-hold")
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
      sleep(1)
      app.staticTexts["for my own relays"].firstMatch.tap()
      let opened = app.descendants(matching: .any)["post.opened"]
      XCTAssertTrue(opened.waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "protect-\(name)-opened")
      opened.buttons["row.action.more"].tap()
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name == "english" ? "Relays" : "リレー")).firstMatch
        .tap()
      XCTAssertTrue(app.buttons["postRelays.check"].waitForExistence(timeout: 5))
      XCTAssertFalse(app.textFields["postRelays.new"].exists)
      sleep(1)
      attach(app, "protect-\(name)-relays")
      app.terminate()
    }
  }

  /// Whom a protected answer is for may never see it: the line that stays says so, also with the largest text, and there
  /// is still room to write.
  @MainActor
  func testAProtectedReplySaysWhoSeesIt() {
    for (name, app, size) in [
      ("japanese", XCUIApplication.inJapanese(), "L"), ("largest", XCUIApplication.inEnglish(), "AccessibilityXXXL"),
    ] {
      let app = launch(app, size: size)
      let text = compose(app, with: app.buttons.matching(identifier: "row.action.reply").firstMatch)
      app.buttons["composer.menu"].tap()
      let words = name == "japanese" ? "この投稿を保護" : "Protect this post"
      let protect = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
      XCTAssertTrue(protect.waitForExistence(timeout: 5))
      for _ in 0..<3 where !protect.isHittable { app.swipeUp() }
      sleep(1)
      attach(app, "protect-reply-\(name)-menu")
      protect.tap()
      XCTAssertTrue(app.descendants(matching: .any)["composer.protected"].waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "protect-reply-\(name)")
      XCTAssertGreaterThan(text.frame.height, 44)
      app.terminate()
    }
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    (attachment.name, attachment.lifetime) = (name, .keepAlways)
    add(attachment)
  }
}
