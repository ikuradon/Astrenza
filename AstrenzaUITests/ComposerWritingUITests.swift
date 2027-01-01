import XCTest

/// Emoji in the keyboard's place and from the sheet, and letters that look otherwise (docs/spec.md, "The composer"), on the
/// fixture account that writes. No network.
final class ComposerWritingUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += [
      "-AstrenzaAccountFixture", "account-writer-composer", "-AutomaticMinimizationEnabled", "NO",
    ]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func compose(_ app: XCUIApplication) -> XCUIElement {
    app.buttons["home.compose"].tap()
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

  /// Several in a row without leaving the text, and the composer stands still when the keyboard goes and comes. Then one
  /// from the sheet, and one by its name.
  @MainActor
  func testEmojiInARowInTheKeyboardsPlace() {
    let app = launch()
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
    emojiFromTheSheetAndByItsName(app, after: ":synthetic_cat::synthetic_cat:\n")
    post.tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    let row = app.cells.containing(NSPredicate(format: "label CONTAINS 'a fish'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    attach(app, "emoji-posted")
  }

  /// A tap on the tool opens the sheet, as before.
  @MainActor
  private func emojiFromTheSheetAndByItsName(_ app: XCUIApplication, after before: String) {
    let (text, cat) = (app.descendants(matching: .any)["composer.text"], emoji(app, "synthetic_cat"))
    app.buttons["composer.emoji"].tap()
    XCTAssertTrue(app.buttons["emoji.close"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "emoji-sheet")
    // Its set stands under the index until the index leads there.
    app.buttons.matching(identifier: "emoji.index.entry")["Synthetic sea"].tap()
    XCTAssertTrue(cat.waitForExistence(timeout: 5))
    sleep(1)
    cat.tap()
    let written = before + ":synthetic_cat:"
    wait(for: [expectation(for: NSPredicate(format: "value == %@", written), evaluatedWith: text)], timeout: 5)
    // No space first: the kana keyboard makes a wide one of it.
    text.typeText("a fish :syn")
    let fish = app.buttons.matching(
      NSPredicate(format: "identifier == 'composer.suggestion' AND label CONTAINS 'synthetic_fish'")
    ).firstMatch
    XCTAssertTrue(fish.waitForExistence(timeout: 5))
    // The first tap may only bring the keyboard back.
    for _ in 0..<3 where fish.exists {
      fish.tap()
      _ = fish.waitForNonExistence(timeout: 3)
    }
    XCTAssertEqual(text.value as? String, written + "a fish :synthetic_fish:")
  }

  /// A word is written in bold, then in another style, and is plain again.
  @MainActor
  func testLettersOfASelectionTakeAStyle() {
    let app = launch()
    let text = compose(app)
    text.typeText("hello")
    XCTAssertTrue(app.buttons["composer.letters"].waitForNonExistence(timeout: 5))
    showKeyboard(app, text)
    text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 25, dy: 18)).doubleTap()
    let letters = app.buttons["composer.letters"]
    XCTAssertTrue(letters.waitForExistence(timeout: 5))
    attach(app, "letters-selected")
    letters.tap()
    let style = app.buttons.matching(identifier: "composer.letters.style").firstMatch
    XCTAssertTrue(style.waitForExistence(timeout: 5))
    style.tap()
    XCTAssertEqual(text.value as? String, "𝗵𝗲𝗹𝗹𝗼")
    attach(app, "letters-bold")
    app.buttons.matching(identifier: "composer.letters.style").element(boundBy: 1).tap()
    XCTAssertEqual(text.value as? String, "𝘩𝘦𝘭𝘭𝘰")
    app.buttons["composer.letters.normal"].tap()
    XCTAssertEqual(text.value as? String, "hello")
    app.buttons["composer.letters.close"].tap()
    XCTAssertTrue(app.buttons["composer.emoji"].waitForExistence(timeout: 5))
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
    let app = launch()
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
