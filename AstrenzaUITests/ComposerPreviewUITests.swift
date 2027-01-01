import XCTest

/// The preview of what is written (docs/spec.md, "The composer"), on the fixture account that writes and has custom emoji.
/// No network.
final class ComposerPreviewUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func compose(_ app: XCUIApplication, size: String = "L") -> XCUIElement {
    app.launchArguments += [
      "-AstrenzaAccountFixture", "account-writer-composer", "-AstrenzaFixturePicker", "synthetic",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)", "-AutomaticMinimizationEnabled", "NO",
    ]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    app.buttons["home.compose"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    return text
  }

  /// A custom emoji that was picked stands over the tools, and a tap on it shows the post; the writing goes on after that.
  /// From the menu, in Japanese in the dark and with the largest text, it is a thread with a picture.
  @MainActor
  func testThePreviewOfWhatIsWritten() {
    var app = XCUIApplication.inEnglish()
    var text = compose(app)
    let emoji = app.buttons["composer.customEmoji"]
    XCTAssertFalse(emoji.exists)
    app.buttons["composer.emoji"].tap()
    let sea = app.buttons.matching(identifier: "emoji.index.entry")["Synthetic sea"]
    XCTAssertTrue(sea.waitForExistence(timeout: 5))
    sea.tap()
    sleep(1)
    app.buttons.matching(identifier: "emoji.choice")["synthetic_cat"].tap()
    XCTAssertTrue(emoji.waitForExistence(timeout: 5))
    XCTAssertEqual(emoji.label, "Custom emoji: synthetic_cat")
    XCTAssertEqual(text.value as? String, ":synthetic_cat:")
    XCTAssertTrue(app.keyboards.keys.firstMatch.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "preview-line")
    // The first touch counts, with the keyboard up.
    emoji.tap()
    let post = posts(in: app).firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    XCTAssertFalse(post.buttons["row.action.reply"].isEnabled)
    sleep(1)
    attach(app, "preview-light")
    app.buttons["composer.preview.done"].tap()
    XCTAssertTrue(post.waitForNonExistence(timeout: 5))
    XCTAssertEqual(text.value as? String, ":synthetic_cat:")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the writing does not go on by itself")
    app.typeText(" and more")
    XCTAssertEqual(text.value as? String, ":synthetic_cat: and more")
    // Nobody hears of a typed address before the post is out.
    app.typeText(" https://media.example.com/typed.png")
    emoji.tap()
    XCTAssertTrue(post.buttons["Load"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "preview-typed")
    app.terminate()

    XCUIDevice.shared.appearance = .dark
    for (name, size) in [("japanese", "L"), ("largest", "AccessibilityXXXL")] {
      app = name == "japanese" ? .inJapanese() : .inEnglish()
      text = compose(app, size: size)
      text.typeText("One :synthetic_cat: https://example.com/page")
      app.buttons["composer.addPictures"].tap()
      XCTAssertTrue(app.descendants(matching: .any)["composer.picture"].waitForExistence(timeout: 10))
      app.buttons["composer.addPost"].tap()
      text.typeText("Two")
      openPreview(app, name == "japanese" ? "プレビュー" : "Preview")
      XCTAssertTrue(posts(in: app).element(boundBy: 1).waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "preview-\(name)")
      app.terminate()
    }
  }

  /// By what it says: a menu does not give away more.
  @MainActor
  private func openPreview(_ app: XCUIApplication, _ entry: String) {
    // Typing hides the keyboard of a simulator, and it comes back after a while, over a menu that is open by then.
    app.descendants(matching: .any)["composer.text"].tap()
    sleep(2)
    app.buttons["composer.menu"].tap()
    let button = app.cells.buttons[entry]
    // The largest text shows only a part of the menu.
    for isAbove in [true, false, false] where !button.waitForExistence(timeout: 2) {
      let entries = app.collectionViews.allElementsBoundByIndex.last
      if isAbove { entries?.swipeDown() } else { entries?.swipeUp() }
    }
    XCTAssertTrue(button.waitForExistence(timeout: 5))
    attach(app, "preview-menu-\(entry)")
    button.tap()
  }

  @MainActor
  private func posts(in app: XCUIApplication) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(identifier: "composer.preview.post")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    (attachment.name, attachment.lifetime) = (name, .keepAlways)
    add(attachment)
  }
}
