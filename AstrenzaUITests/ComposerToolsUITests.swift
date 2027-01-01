import XCTest

/// The tools of the composer (docs/spec.md, "The composer") on the fixture account that writes and has people and
/// hashtags to suggest. No network.
final class ComposerToolsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func compose(_ app: XCUIApplication, _ arguments: [String] = []) -> XCUIElement {
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-composer"] + arguments
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    app.buttons["home.compose"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    return text
  }

  @MainActor
  private func suggestion(_ app: XCUIApplication, _ words: String...) -> XCUIElement {
    words.reduce(app.buttons.matching(identifier: "composer.suggestion")) { found, word in
      found.matching(NSPredicate(format: "label CONTAINS %@", word))
    }.firstMatch
  }

  /// Typing into a simulator hides its keyboard, and the strip moves up when it comes back: a tap at that moment misses it.
  @MainActor
  private func pick(_ app: XCUIApplication, _ word: String) {
    let (found, keyboard) = (suggestion(app, word), app.keyboards.firstMatch)
    XCTAssertTrue(found.waitForExistence(timeout: 5))
    var place = CGRect.zero
    for _ in 0..<20 {
      if keyboard.exists, found.frame.maxY <= keyboard.frame.minY, found.frame == place { break }
      place = found.frame
      _ = XCTWaiter().wait(for: [expectation(description: "a while")], timeout: 0.5)
    }
    found.tap()
  }

  /// People and hashtags are put in at the cursor, the post is covered for a reason, and its reader finds both.
  @MainActor
  func testAPostWithPeopleHashtagsAndAWarning() {
    let app = XCUIApplication.inEnglish()
    let text = compose(app)
    attach(app, "tools")
    app.buttons["composer.mention"].tap()
    // Before anything was typed: whom the account wrote to last.
    XCTAssertTrue(suggestion(app, "ハナコ").waitForExistence(timeout: 5))
    XCTAssertTrue(
      app.buttons["composer.mention"].waitForNonExistence(timeout: 5), "the strip stands in the row's place")
    text.typeText("3")
    XCTAssertTrue(suggestion(app, "Example Author 3").waitForExistence(timeout: 5))
    attach(app, "tools-people")
    pick(app, "Example Author 3")
    XCTAssertEqual(text.value as? String, "@Example Author 3 ")
    text.typeText("and @other")
    pick(app, "other@example.com")
    let value = text.value as? String ?? ""
    XCTAssertTrue(value.hasPrefix("@Example Author 3 and @Example Author 3 (npub1"), value)
    app.buttons["composer.hashtag"].tap()
    XCTAssertTrue(suggestion(app, "#写真").waitForExistence(timeout: 5))
    attach(app, "tools-hashtags")
    pick(app, "#Synthetic")
    text.typeText("done")

    app.buttons["composer.warning"].tap()
    let reason = app.textFields["composer.warning.reason"]
    XCTAssertTrue(reason.waitForExistence(timeout: 5))
    app.typeText("the end of a story")
    XCTAssertEqual(reason.value as? String, "the end of a story", "the keyboard went to the line for the reason")
    XCTAssertTrue(app.buttons["composer.warning"].isSelected)
    attach(app, "tools-warning")
    app.buttons["composer.post"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    let covered = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "the end of a story")
    ).firstMatch
    XCTAssertTrue(covered.waitForExistence(timeout: 5))
    attach(app, "tools-posted")
  }

  /// From a profile the composer begins with its person.
  @MainActor
  func testAPersonIsMentionedFromTheirProfile() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-composer"]
    app.launch()
    let post = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "Synthetic note 39:")).firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 10))
    post.buttons["row.name"].firstMatch.tap()
    XCTAssertTrue(app.buttons["profile.menu"].waitForExistence(timeout: 5))
    app.buttons["profile.menu"].tap()
    attach(app, "tools-profile")
    app.buttons["profile.mention"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertEqual(text.value as? String, "@Example Author 5 ")
  }

  /// With the kana keyboard: a name is found from its first syllables while they are still being converted, a tap takes
  /// the place of them, and the next word is converted after it.
  @MainActor
  func testANameIsFoundWhileItIsConverted() throws {
    let app = XCUIApplication.inJapanese()
    let text = compose(app)
    app.buttons["composer.mention"].tap()
    let key = { (kana: String) in app.keyboards.descendants(matching: .any)[kana].firstMatch }
    try XCTSkipUnless(key("は").isHittable, "this simulator writes with the Mac's keyboard")
    for kana in ["は", "な"] { key(kana).tap() }
    XCTAssertTrue(suggestion(app, "ハナコ").waitForExistence(timeout: 5))
    XCTAssertEqual(text.value as? String, "@はな")
    attach(app, "tools-converting")
    suggestion(app, "ハナコ").tap()
    XCTAssertEqual(text.value as? String, "@ハナコ ")
    for kana in ["や", "ま"] { key(kana).tap() }
    XCTAssertEqual(text.value as? String, "@ハナコ やま")
    attach(app, "tools-converted")
  }

  /// In Japanese in the dark, and with the largest text: the row and the strip are whole, and there is room to write.
  @MainActor
  func testTheToolsFitEverywhere() {
    XCUIDevice.shared.appearance = .dark
    for (name, app, size) in [
      ("japanese", XCUIApplication.inJapanese(), "UICTContentSizeCategoryL"),
      ("largest", XCUIApplication.inEnglish(), "UICTContentSizeCategoryAccessibilityXXXL"),
    ] {
      let text = compose(app, ["-UIPreferredContentSizeCategoryName", size])
      app.buttons["composer.warning"].tap()
      XCTAssertTrue(app.textFields["composer.warning.reason"].waitForExistence(timeout: 5))
      attach(app, "tools-\(name)")
      for tool in ["addPictures", "emoji", "warning", "mention", "hashtag", "menu"].map({ "composer.\($0)" }) {
        XCTAssertTrue(app.buttons[tool].isHittable, "\(tool) at \(size)")
      }
      app.buttons["composer.mention"].tap()
      XCTAssertTrue(suggestion(app, "ハナコ").waitForExistence(timeout: 5))
      attach(app, "tools-people-\(name)")
      suggestion(app, "ハナコ").tap()
      text.typeText("!")
      XCTAssertEqual(text.value as? String, "@ハナコ !")
      XCTAssertEqual(app.staticTexts["composer.length"].label, name == "japanese" ? "6文字" : "6 characters")
      XCTAssertGreaterThan(text.frame.height, 40, "no room to write at \(size)")
      app.terminate()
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
