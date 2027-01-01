import XCTest

/// Emoji in the keyboard's place, letters that look otherwise and protected posts (docs/spec.md, "The composer" and
/// "Protected posts"), on the fixture account that writes. No network.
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

  @MainActor
  private func emoji(_ app: XCUIApplication, _ label: String) -> XCUIElement {
    app.buttons.matching(identifier: "emoji.choice").matching(NSPredicate(format: "label == %@", label))
      .firstMatch
  }

  /// Several in a row without leaving the text, and the composer stands still when the keyboard goes and comes.
  @MainActor
  func testEmojiInARowInTheKeyboardsPlace() {
    let app = launch(.inEnglish())
    let text = compose(app)
    let (tool, post) = (app.buttons["composer.emoji"], app.buttons["composer.post"])
    let (toolPlace, postPlace, textPlace) = (tool.frame, post.frame, text.frame)
    attach(app, "panel-before")
    tool.press(forDuration: 0.8)
    let panel = app.descendants(matching: .any)["composer.panel"]
    XCTAssertTrue(panel.waitForExistence(timeout: 5))
    XCTAssertTrue(app.navigationBars["Emoji"].waitForNonExistence(timeout: 5), "a long press is no tap")
    sleep(2)
    attach(app, "panel-light")
    XCTAssertEqual(tool.frame, toolPlace)
    XCTAssertEqual(post.frame, postPlace)
    XCTAssertEqual(text.frame, textPlace)
    let (cat, space) = (emoji(app, "synthetic_cat"), app.buttons["composer.panel.space"])
    XCTAssertTrue(cat.waitForExistence(timeout: 5))
    cat.tap()
    cat.tap()
    app.buttons["composer.panel.return"].tap()
    cat.tap()
    space.tap()
    XCTAssertEqual(text.value as? String, ":synthetic_cat::synthetic_cat:\n:synthetic_cat: ")
    app.buttons["composer.panel.delete"].tap()
    XCTAssertEqual(text.value as? String, ":synthetic_cat::synthetic_cat:\n:synthetic_cat:")
    app.buttons["composer.panel.delete"].tap()
    XCTAssertEqual(text.value as? String, ":synthetic_cat::synthetic_cat:\n", "an emoji goes as a whole")
    attach(app, "panel-written")
    app.buttons["composer.panel.keyboard"].tap()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.keys.firstMatch.waitForExistence(timeout: 5))
    sleep(1)
    // A tap opens the sheet, as before.
    tool.tap()
    XCTAssertTrue(app.buttons["emoji.close"].waitForExistence(timeout: 5))
  }

  @MainActor
  func testTheEmojiPanelInTheDarkInJapaneseAndWithTheLargestText() {
    XCUIDevice.shared.appearance = .dark
    for (name, app, size) in [
      ("japanese", XCUIApplication.inJapanese(), "L"), ("largest", XCUIApplication.inEnglish(), "AccessibilityXXXL"),
    ] {
      let app = launch(app, size: size)
      _ = compose(app)
      app.buttons["composer.emoji"].press(forDuration: 0.8)
      let sea = app.buttons.matching(identifier: "emoji.index.entry")["Synthetic sea"]
      XCTAssertTrue(sea.waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["composer.panel.delete"].isHittable)
      sleep(1)
      attach(app, "panel-\(name)")
      sea.tap()
      XCTAssertTrue(emoji(app, "synthetic_cat").waitForExistence(timeout: 5))
      if name == "japanese" {
        // Held sideways the keyboard is lower, and so are they.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.descendants(matching: .any)["composer.panel"].waitForNonExistence(timeout: 5))
        sleep(2)
        app.buttons["composer.emoji"].press(forDuration: 0.8)
        XCTAssertTrue(sea.waitForExistence(timeout: 5))
        sea.tap()
        XCTAssertTrue(emoji(app, "synthetic_cat").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["composer.post"].isHittable)
        sleep(1)
        attach(app, "panel-sideways")
        XCUIDevice.shared.orientation = .portrait
      }
      app.terminate()
    }
  }

  /// A word is written in bold, then in another style, and is plain again.
  @MainActor
  func testLettersOfASelectionTakeAStyle() {
    for (name, app) in [("english", XCUIApplication.inEnglish()), ("japanese", .inJapanese())] {
      XCUIDevice.shared.appearance = name == "japanese" ? .dark : .light
      let app = launch(app)
      let text = compose(app)
      text.typeText("hello")
      XCTAssertTrue(app.buttons["composer.letters"].waitForNonExistence(timeout: 5))
      showKeyboard(app, text)
      text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 25, dy: 18)).doubleTap()
      let letters = app.buttons["composer.letters"]
      XCTAssertTrue(letters.waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "letters-\(name)-selected")
      letters.tap()
      let style = app.buttons.matching(identifier: "composer.letters.style").firstMatch
      XCTAssertTrue(style.waitForExistence(timeout: 5))
      style.tap()
      XCTAssertEqual(text.value as? String, "𝗵𝗲𝗹𝗹𝗼")
      sleep(1)
      attach(app, "letters-\(name)-bold")
      app.buttons.matching(identifier: "composer.letters.style").element(boundBy: 1).tap()
      XCTAssertEqual(text.value as? String, "𝘩𝘦𝘭𝘭𝘰")
      app.buttons["composer.letters.normal"].tap()
      XCTAssertEqual(text.value as? String, "hello")
      app.buttons["composer.letters.close"].tap()
      XCTAssertTrue(app.buttons["composer.emoji"].waitForExistence(timeout: 5))
      app.terminate()
    }
  }

  /// The post is protected, which the composer says, and who may miss it; then nobody reposts it, and every place says why.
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
      XCTAssertTrue(says(app, name == "english" ? "name or quote" : "メンション"))
      sleep(1)
      attach(app, "protect-\(name)-composer")
      app.buttons["composer.post"].tap()
      XCTAssertTrue(text.waitForNonExistence(timeout: 5))

      let row = app.cells.containing(NSPredicate(format: "label CONTAINS 'for my own relays'")).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 5))
      XCTAssertTrue(row.descendants(matching: .any)["row.protected"].waitForExistence(timeout: 5))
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
      XCTAssertTrue(app.textFields["postRelays.new"].waitForNonExistence(timeout: 5))
      sleep(1)
      attach(app, "protect-\(name)-relays")
      app.terminate()
    }
  }

  /// The line that stays while a post is protected.
  @MainActor
  private func says(_ app: XCUIApplication, _ words: String) -> Bool {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == 'composer.protected' AND label CONTAINS %@", words)).firstMatch
      .waitForExistence(timeout: 5)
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

extension ComposerWritingUITests {
  /// The index leads to the last kind, both in the keyboard's place and in the sheet, and marks it.
  @MainActor
  func testTheIndexLeadsToAKindOfEmoji() {
    let app = launch(.inEnglish())
    let text = compose(app)
    let flag = emoji(app, "🏁")
    app.buttons["composer.emoji"].press(forDuration: 0.8)
    showFlags(app)
    XCTAssertTrue(flag.waitForExistence(timeout: 5) && flag.isHittable)
    attach(app, "panel-flags")
    flag.tap()
    XCTAssertEqual(text.value as? String, "🏁")
    app.buttons["composer.panel.keyboard"].tap()
    XCTAssertTrue(app.keyboards.keys.firstMatch.waitForExistence(timeout: 5))
    sleep(1)
    app.buttons["composer.emoji"].tap()
    XCTAssertTrue(app.buttons["emoji.close"].waitForExistence(timeout: 5))
    showFlags(app)
    XCTAssertTrue(flag.waitForExistence(timeout: 5) && flag.isHittable)
    attach(app, "sheet-flags")
  }

  @MainActor
  private func showFlags(_ app: XCUIApplication) {
    let index = app.descendants(matching: .any)["emoji.index"]
    XCTAssertTrue(index.waitForExistence(timeout: 5))
    sleep(1)
    let flags = app.buttons.matching(identifier: "emoji.index.entry")["Flags"]
    // Out of sight it is there, but has no place that `isHittable` could ask for.
    let strip = index.frame.insetBy(dx: -1, dy: -1)
    for _ in 0..<4 where !(flags.exists && strip.contains(flags.frame)) { index.swipeLeft() }
    XCTAssertFalse(flags.isSelected)
    flags.tap()
    sleep(1)
    XCTAssertTrue(flags.isSelected)
  }
}
