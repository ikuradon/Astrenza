import UIKit
import XCTest

/// The tools of the composer (docs/spec.md, "The composer") on the fixture account that writes and has people, hashtags and
/// emoji to suggest. No network.
final class ComposerToolsUITests: XCTestCase {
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
  private func compose(
    _ app: XCUIApplication, fixture: String = "account-writer-composer", _ arguments: [String] = []
  ) -> XCUIElement {
    app.launchArguments += ["-AstrenzaAccountFixture", fixture] + arguments
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return open(app, with: app.buttons["home.compose"])
  }

  @MainActor
  private func open(_ app: XCUIApplication, with button: XCUIElement) -> XCUIElement {
    button.tap()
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
    // A tap may still only bring the keyboard back.
    for _ in 0..<3 where found.exists {
      found.tap()
      _ = found.waitForNonExistence(timeout: 3)
    }
  }

  /// People and hashtags are put in at the cursor, the post is covered for a reason, and its reader finds both.
  @MainActor
  func testAPostWithPeopleHashtagsAndAWarning() {
    let app = XCUIApplication.inEnglish()
    let text = compose(app)
    attach("tools")
    app.buttons["composer.mention"].tap()
    // Before anything was typed: whom the account wrote to last.
    XCTAssertTrue(suggestion(app, "ハナコ").waitForExistence(timeout: 5))
    XCTAssertTrue(
      app.buttons["composer.mention"].waitForNonExistence(timeout: 5), "the strip stands in the row's place")
    text.typeText("3")
    XCTAssertTrue(suggestion(app, "Example Author 3").waitForExistence(timeout: 5))
    attach("tools-people")
    pick(app, "Example Author 3")
    XCTAssertEqual(text.value as? String, "@Example Author 3 ")
    text.typeText("and @other")
    pick(app, "other@example.com")
    let value = text.value as? String ?? ""
    XCTAssertTrue(value.hasPrefix("@Example Author 3 and @Example Author 3 (npub1"), value)
    app.buttons["composer.hashtag"].tap()
    XCTAssertTrue(suggestion(app, "#写真").waitForExistence(timeout: 5))
    attach("tools-hashtags")
    pick(app, "#Synthetic")
    text.typeText("done")

    app.buttons["composer.warning"].tap()
    let reason = app.textFields["composer.warning.reason"]
    XCTAssertTrue(reason.waitForExistence(timeout: 5))
    app.typeText("the end of a story")
    XCTAssertEqual(reason.value as? String, "the end of a story", "the keyboard went to the line for the reason")
    XCTAssertTrue(app.buttons["composer.warning"].isSelected)
    attach("tools-warning")
    app.buttons["composer.post"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    let covered = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "the end of a story")
    ).firstMatch
    XCTAssertTrue(covered.waitForExistence(timeout: 5))
    attach("tools-posted")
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
    attach("tools-converting")
    suggestion(app, "ハナコ").tap()
    XCTAssertEqual(text.value as? String, "@ハナコ ")
    for kana in ["や", "ま"] { key(kana).tap() }
    XCTAssertEqual(text.value as? String, "@ハナコ やま")
    attach("tools-converted")
  }

  @MainActor
  private func attach(_ name: String) {
    // Of the application alone it is cut off when the phone lies on its side.
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

/// What of the composer fits in Japanese and with the largest text, both in the dark: one screen after the other.
extension ComposerToolsUITests {
  @MainActor
  func testTheToolsFitInJapanese() { theToolsFit(.inJapanese(), "japanese", size: "L") }

  @MainActor
  func testTheToolsFitWithTheLargestText() { theToolsFit(.inEnglish(), "largest", size: "AccessibilityXXXL") }

  @MainActor
  private func theToolsFit(_ app: XCUIApplication, _ name: String, size: String) {
    addTeardownBlock { @MainActor in UIPasteboard.general.items = [] }
    XCUIDevice.shared.appearance = .dark
    let picture = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 200)).pngData {
      UIColor.systemTeal.setFill()
      $0.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
    }
    UIPasteboard.general.setData(picture, forPasteboardType: "public.png")
    let text = compose(
      app, fixture: "account-writer-composer-two",
      [
        "-AstrenzaFixturePicker", "synthetic", "-UIPreferredContentSizeCategoryName",
        "UICTContentSizeCategory\(size)", "-AutomaticMinimizationEnabled", "NO",
      ])
    let paste = app.buttons["composer.paste"]
    XCTAssertTrue(paste.waitForExistence(timeout: 5))
    paste.stands(in: text)
    attach("paste-offered-\(name)")
    theEmojiFit(app, name)
    theRowFits(app, text, name)
    aThreadFits(app, text, name)
    theAccountFits(app, text, name)
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    aReplyFits(app, name)
    thePeopleFit(app, text, name)
  }

  /// In the keyboard's place, and for the phone held sideways, where the keyboard is lower, and so are they.
  @MainActor
  private func theEmojiFit(_ app: XCUIApplication, _ name: String) {
    let (tool, panel) = (app.buttons["composer.emoji"], app.descendants(matching: .any)["composer.panel"])
    let sea = app.buttons.matching(identifier: "emoji.index.entry")["Synthetic sea"]
    let cat = app.buttons.matching(identifier: "emoji.choice")
      .matching(NSPredicate(format: "label == 'synthetic_cat'")).firstMatch
    tool.press(forDuration: 0.8)
    XCTAssertTrue(sea.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["composer.panel.delete"].isHittable)
    sleep(1)
    attach("panel-\(name)")
    sea.tap()
    XCTAssertTrue(cat.waitForExistence(timeout: 5))
    if name == "japanese" {
      XCUIDevice.shared.orientation = .landscapeLeft
      XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
      sleep(2)
      tool.press(forDuration: 0.8)
      XCTAssertTrue(sea.waitForExistence(timeout: 5))
      sea.tap()
      XCTAssertTrue(cat.waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["composer.post"].isHittable)
      sleep(1)
      attach("panel-sideways")
      XCUIDevice.shared.orientation = .portrait
    } else {
      app.buttons["composer.panel.keyboard"].tap()
    }
    XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    sleep(1)
  }

  /// The row and the strip are whole, also under the line for a warning.
  @MainActor
  private func theRowFits(_ app: XCUIApplication, _ text: XCUIElement, _ name: String) {
    app.buttons["composer.warning"].tap()
    XCTAssertTrue(app.textFields["composer.warning.reason"].waitForExistence(timeout: 5))
    attach("tools-\(name)")
    for tool in ["addPictures", "emoji", "warning", "mention", "hashtag", "menu"].map({ "composer.\($0)" }) {
      XCTAssertTrue(app.buttons[tool].isHittable, "\(tool) in \(name)")
    }
    app.buttons["composer.mention"].tap()
    XCTAssertTrue(suggestion(app, "ハナコ").waitForExistence(timeout: 5))
    attach("tools-people-\(name)")
    suggestion(app, "ハナコ").tap()
    text.typeText("!")
    XCTAssertEqual(text.value as? String, "@ハナコ !")
    XCTAssertEqual(app.staticTexts["composer.length"].label, name == "japanese" ? "6文字" : "6 characters")
    XCTAssertGreaterThan(text.frame.height, 40, "no room to write in \(name)")
  }

  /// Two posts more, a picture in the one between the others, and the list of drafts it goes to.
  @MainActor
  private func aThreadFits(_ app: XCUIApplication, _ text: XCUIElement, _ name: String) {
    for word in ["Two", "Three"] {
      app.buttons["composer.addPost"].tap()
      text.typeText(word)
    }
    app.buttons["composer.previousPost"].tap()
    app.buttons["composer.addPictures"].tap()
    XCTAssertTrue(app.buttons["composer.picture"].firstMatch.waitForExistence(timeout: 10))
    attach("thread-\(name)")
    XCTAssertGreaterThan(text.frame.height, 40, "no room to write in \(name)")
    XCTAssertGreaterThanOrEqual(text.frame.minY, app.navigationBars.firstMatch.frame.maxY, "too high in \(name)")
    XCTAssertTrue(app.buttons["composer.menu"].isHittable && app.buttons["composer.emoji"].isHittable)
    app.openComposerMenu(with: name == "japanese" ? "下書きに残して新規投稿" : "Keep this and write another").tap()
    XCTAssertTrue(app.buttons["composer.previousPost"].waitForNonExistence(timeout: 5))
    app.openComposerMenu(with: name == "japanese" ? "下書き（1件）" : "Drafts (1)").tap()
    XCTAssertTrue(app.buttons["drafts.draft"].firstMatch.waitForExistence(timeout: 5))
    attach("drafts-\(name)")
    app.buttons["drafts.close"].tap()
    XCTAssertTrue(app.buttons["drafts.close"].waitForNonExistence(timeout: 5))
    // The sheet with the emoji, over the one that has just gone.
    app.buttons["composer.emoji"].tap()
    XCTAssertTrue(app.buttons["emoji.choice"].firstMatch.waitForExistence(timeout: 5))
    attach("emoji-\(name)")
    app.buttons["emoji.close"].tap()
    XCTAssertTrue(app.buttons["emoji.close"].waitForNonExistence(timeout: 5))
  }

  /// The pill with a name, and its menu.
  @MainActor
  private func theAccountFits(_ app: XCUIApplication, _ text: XCUIElement, _ name: String) {
    text.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    text.typeText("One\nTwo")
    XCTAssertGreaterThan(text.frame.height, 60, "no room to write in \(name)")
    app.buttons["composer.account"].tap()
    let second = app.buttons["Second Example"]
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    sleep(1)
    attach("account-menu-\(name)")
    second.tap()
    XCTAssertTrue(second.waitForNonExistence(timeout: 5))
    attach("account-\(name)")
  }

  /// It says whom it answers, and shows the post once there is room.
  @MainActor
  private func aReplyFits(_ app: XCUIApplication, _ name: String) {
    let text = open(app, with: app.buttons.matching(identifier: "row.action.reply").firstMatch)
    XCTAssertTrue(app.buttons["composer.people"].waitForExistence(timeout: 5))
    XCTAssertGreaterThan(text.frame.height, 60, "no room to write in \(name)")
    attach("height-reply-\(name)")
    let answered = app.descendants(matching: .any)["composer.answered"]
    app.buttons["composer.height"].tap()
    XCTAssertTrue(answered.waitForExistence(timeout: 5))
    XCTAssertGreaterThan(text.frame.height, 60, "no room to write in \(name)")
    attach("height-reply-full-\(name)")
    app.buttons["composer.height"].tap()
    XCTAssertTrue(answered.waitForNonExistence(timeout: 5))
  }

  /// One line, lines to write in, and the ticks. Held sideways the phone has room for it between the tools. Whoever is
  /// answered and not told is named in it all the same.
  @MainActor
  private func thePeopleFit(_ app: XCUIApplication, _ text: XCUIElement, _ name: String) {
    let line = app.buttons["composer.people"]
    app.buttons["composer.mention"].tap()
    pick(app, "ハナコ")
    app.buttons["composer.mention"].tap()
    app.typeText("3")
    pick(app, "Example Author 3")
    app.buttons["composer.hashtag"].tap()
    pick(app, "#写真")
    XCTAssertTrue(line.waitForExistence(timeout: 5))
    sleep(1)
    attach("people-\(name)")
    XCTAssertGreaterThan(text.frame.height, 60, "no room to write in \(name)")
    XCTAssertLessThan(line.frame.height, 40, "more than one line in \(name)")
    XCUIDevice.shared.orientation = .landscapeLeft
    sleep(2)
    text.tap()
    sleep(1)
    attach("people-\(name)-on-its-side")
    XCTAssertGreaterThan(text.frame.height, 40, "no room to write on its side in \(name)")
    let tool = app.buttons["composer.mention"].frame
    XCTAssertEqual(line.frame.midY, tool.midY, accuracy: 4)
    XCTAssertLessThanOrEqual(tool.maxY, app.keyboards.firstMatch.frame.minY + 1, "under the keyboard in \(name)")
    XCUIDevice.shared.orientation = .portrait
    sleep(2)
    line.tap()
    let answered = app.buttons.matching(identifier: "composer.people.person").firstMatch
    XCTAssertTrue(answered.waitForExistence(timeout: 5))
    answered.tap()
    attach("people-ticks-\(name)")
    app.buttons["composer.people.done"].tap()
    XCTAssertTrue(answered.waitForNonExistence(timeout: 5))
    let words = name == "japanese" ? "返信先: " : "Replying to "
    XCTAssertTrue(line.label.hasPrefix(words + "Example Author 5"), line.label)
  }
}
