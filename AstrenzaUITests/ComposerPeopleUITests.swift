import XCTest

/// Whom a post tells (docs/spec.md, "The composer"), on the fixture account that writes and has people and hashtags to
/// suggest. No network.
final class ComposerPeopleUITests: XCTestCase {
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
    return text
  }

  /// With taps alone where nothing is `typed`, so that the keyboard stays where it is. Typing hides it, and what is above
  /// it moves when it comes back.
  @MainActor
  private func pick(_ app: XCUIApplication, _ tool: String, _ word: String, typed: String = "") {
    app.buttons[tool].tap()
    if !typed.isEmpty { app.typeText(typed) }
    let found = app.buttons.matching(identifier: "composer.suggestion")
      .matching(NSPredicate(format: "label CONTAINS %@", word)).firstMatch
    XCTAssertTrue(found.waitForExistence(timeout: 5))
    for _ in 0..<3 where found.exists {
      found.tap()
      if found.waitForNonExistence(timeout: 3) { return }
    }
    XCTAssertTrue(found.waitForNonExistence(timeout: 5))
  }

  /// The line comes with the first person, where nothing moves for it. A tick taken away is said there, and is still away
  /// when the draft is opened again.
  @MainActor
  func testAPersonIsNotTold() {
    let app = launch(.inEnglish())
    let text = compose(app)
    let (line, post) = (app.buttons["composer.people"], app.buttons["composer.post"])
    sleep(1)
    XCTAssertTrue(line.waitForNonExistence(timeout: 5))
    let (place, top) = (post.frame, text.frame.minY)
    attach(app, "people-none")
    pick(app, "composer.mention", "ハナコ")
    XCTAssertTrue(line.waitForExistence(timeout: 5))
    XCTAssertEqual(line.label, "Tells ハナコ")
    sleep(1)
    attach(app, "people-one")
    XCTAssertEqual(post.frame, place)
    XCTAssertEqual(text.frame.minY, top)
    pick(app, "composer.mention", "Example Author 5")
    XCTAssertEqual(line.label, "Tells ハナコ and Example Author 5")
    pick(app, "composer.hashtag", "#写真")
    pick(app, "composer.hashtag", "#テスト")
    XCTAssertEqual(text.frame.minY, top, "there was room for the second line of the text")
    pick(app, "composer.mention", "Example Author 3", typed: "3")
    XCTAssertEqual(line.label, "Tells ハナコ, Example Author 5 and 1 more")
    XCTAssertEqual(app.descendants(matching: .any)["composer.hashtags"].label, "Hashtags: #写真, #テスト")
    sleep(1)
    attach(app, "people-many")

    let written = text.value as? String
    line.tap()
    let person = app.buttons.matching(identifier: "composer.people.person")
      .matching(NSPredicate(format: "label CONTAINS 'Example Author 5'")).firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    XCTAssertTrue(person.isSelected)
    person.tap()
    XCTAssertFalse(person.isSelected)
    sleep(1)
    attach(app, "people-ticks")
    app.buttons["composer.people.done"].tap()
    XCTAssertTrue(person.waitForNonExistence(timeout: 5))
    XCTAssertEqual(line.label, "Tells ハナコ and Example Author 3")
    XCTAssertEqual(text.value as? String, written)
    sleep(1)
    attach(app, "people-two")

    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    XCTAssertEqual(compose(app).value as? String, written)
    XCTAssertTrue(line.waitForExistence(timeout: 5))
    XCTAssertEqual(line.label, "Tells ハナコ and Example Author 3")
    app.buttons["composer.post"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
  }

  /// In Japanese in the dark, and with the largest text: one line, three lines to write in, and the ticks. Held sideways
  /// the phone has room for it between the tools.
  @MainActor
  func testThePeopleFitEverywhere() {
    XCUIDevice.shared.appearance = .dark
    for (name, app, size) in [
      ("japanese", XCUIApplication.inJapanese(), "L"), ("largest", XCUIApplication.inEnglish(), "AccessibilityXXXL"),
    ] {
      let app = launch(app, size: size)
      let text = compose(app, with: app.buttons.matching(identifier: "row.action.reply").firstMatch)
      let line = app.buttons["composer.people"]
      XCTAssertTrue(line.waitForExistence(timeout: 5))
      pick(app, "composer.mention", "ハナコ")
      pick(app, "composer.mention", "Example Author 3", typed: "3")
      pick(app, "composer.hashtag", "#写真")
      sleep(1)
      attach(app, "people-\(name)")
      XCTAssertGreaterThan(text.frame.height, 60, "no room to write at \(size)")
      XCTAssertLessThan(line.frame.height, 40, "more than one line at \(size)")
      XCUIDevice.shared.orientation = .landscapeLeft
      sleep(2)
      text.tap()
      sleep(1)
      attach(app, "people-\(name)-on-its-side")
      XCTAssertGreaterThan(text.frame.height, 40, "no room to write on its side at \(size)")
      let tool = app.buttons["composer.mention"].frame
      XCTAssertEqual(line.frame.midY, tool.midY, accuracy: 4)
      XCTAssertLessThanOrEqual(tool.maxY, app.keyboards.firstMatch.frame.minY + 1, "under the keyboard at \(size)")
      XCUIDevice.shared.orientation = .portrait
      sleep(2)
      line.tap()
      let people = app.buttons.matching(identifier: "composer.people.person")
      XCTAssertTrue(people.firstMatch.waitForExistence(timeout: 5))
      people.firstMatch.tap()
      sleep(1)
      attach(app, "people-ticks-\(name)")
      app.terminate()
    }
  }

  /// Whoever is answered and not told is named beside those who are: somebody left out, and then, going on below that
  /// answer, oneself.
  @MainActor
  func testAReplySaysWhomItAnswersAlsoWhenTheyAreNotTold() {
    for (name, app, size) in [
      ("english", XCUIApplication.inEnglish(), "L"), ("japanese", .inJapanese(), "L"),
      ("largest", .inEnglish(), "AccessibilityXXXL"),
    ] {
      XCUIDevice.shared.appearance = name == "japanese" ? .dark : .light
      let app = launch(app, size: size)
      let text = compose(app, with: app.buttons.matching(identifier: "row.action.reply").firstMatch)
      let line = app.buttons["composer.people"]
      pick(app, "composer.mention", "ハナコ")
      line.tap()
      let answered = app.buttons.matching(identifier: "composer.people.person").firstMatch
      XCTAssertTrue(answered.waitForExistence(timeout: 5))
      answered.tap()
      app.buttons["composer.people.done"].tap()
      XCTAssertTrue(answered.waitForNonExistence(timeout: 5))
      let words = name == "japanese" ? ("返信先: ", "、ハナコに通知") : ("Replying to ", ", Tells ハナコ")
      XCTAssertEqual(line.label, words.0 + "Example Author 5" + words.1)
      sleep(1)
      attach(app, "people-left-out-\(name)")
      if size == "L" { XCTAssertGreaterThan(line.frame.width, 260, "only a picture of who is told in \(name)") }
      text.typeText("my own answer")
      app.buttons["composer.post"].tap()
      XCTAssertTrue(text.waitForNonExistence(timeout: 5))
      let row = app.cells.containing(NSPredicate(format: "label CONTAINS 'my own answer'")).firstMatch
      // Above what is on the screen, where the largest text had to be scrolled to the button.
      for _ in 0..<3 where !row.waitForExistence(timeout: 3) { app.swipeDown() }
      _ = compose(app, with: row.buttons["row.action.reply"])
      XCTAssertTrue(line.waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "people-own-\(name)")
      // The account has no name here.
      XCTAssertTrue(line.label.hasPrefix(words.0 + "npub1") && line.label.hasSuffix(words.1), line.label)
      XCTAssertLessThan(line.frame.height, 40, "more than one line at \(size)")
      app.terminate()
    }
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    // Of the application alone it is cut off when the phone lies on its side.
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
