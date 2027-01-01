import XCTest

/// Threads, drafts, emoji and the pictures of the composer (docs/spec.md, "The composer") on the fixture account that
/// writes. Its pictures are synthetic. No network.
final class ComposerThreadUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func compose(
    _ app: XCUIApplication, fixture: String = "account-writer-composer", _ arguments: [String] = []
  ) -> XCUIElement {
    app.launchArguments +=
      ["-AstrenzaAccountFixture", fixture, "-AstrenzaFixturePicker", "synthetic"] + arguments
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return openComposer(app)
  }

  @MainActor
  private func openComposer(_ app: XCUIApplication) -> XCUIElement {
    app.buttons["home.compose"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    return text
  }

  /// `entry`: one that stands in the menu, by what it says: a menu does not give away more.
  @MainActor
  private func openMenu(_ app: XCUIApplication, with entry: String) -> XCUIElement {
    // Typing into a simulator hides its keyboard, and it comes back after a while: over a menu that is open by then.
    let (menu, keyboard) = (app.buttons["composer.menu"], app.keyboards.firstMatch)
    var place = CGRect.zero
    for _ in 0..<10 {
      _ = XCTWaiter().wait(for: [expectation(description: "a while")], timeout: 1)
      if keyboard.exists, menu.frame.maxY <= keyboard.frame.minY, menu.frame == place { break }
      place = menu.frame
    }
    menu.tap()
    let button = app.cells.buttons[entry]
    // The largest text shows only a part of it: its end, or its beginning.
    for isAbove in [true, false, false] where !button.waitForExistence(timeout: 2) {
      let entries = app.collectionViews.allElementsBoundByIndex.last
      if isAbove { entries?.swipeDown() } else { entries?.swipeUp() }
    }
    XCTAssertTrue(button.waitForExistence(timeout: 5), "\(entry) is not in the menu")
    return button
  }

  @MainActor
  private func addPicture(_ app: XCUIApplication, count: Int) {
    app.buttons["composer.addPictures"].tap()
    let shown = app.buttons.matching(identifier: "composer.picture")
    XCTAssertTrue(shown.element(boundBy: count - 1).waitForExistence(timeout: 10))
  }

  @MainActor
  private func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// Three posts, gone through one by one, and all of them out.
  @MainActor
  func testAThreadIsWrittenAndPosted() {
    let app = XCUIApplication.inEnglish()
    let text = compose(app)
    text.typeText("A thread begins")
    app.buttons["composer.addPost"].tap()
    XCTAssertTrue(app.navigationBars["Post 2 of 2"].waitForExistence(timeout: 5))
    text.typeText("and goes on")
    app.buttons["composer.addPost"].tap()
    text.typeText("to its end")
    app.buttons["composer.previousPost"].tap()
    XCTAssertTrue(app.navigationBars["Post 2 of 3"].waitForExistence(timeout: 5))
    XCTAssertEqual(text.value as? String, "and goes on")
    text.typeText(" for a while")
    XCTAssertEqual(text.value as? String, "and goes on for a while")
    attach(app, "thread")
    let remove = openMenu(app, with: "Remove this post")
    attach(app, "thread-menu")
    remove.tap()
    XCTAssertTrue(app.buttons["Remove post"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "thread-remove")
    app.buttons["Remove post"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Post 1 of 2"].waitForExistence(timeout: 5))
    XCTAssertEqual(text.value as? String, "A thread begins")
    app.buttons["composer.post"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    XCTAssertTrue(row(app, "A thread begins").waitForExistence(timeout: 5))
    XCTAssertTrue(row(app, "to its end").waitForExistence(timeout: 5))
    attach(app, "thread-posted")
  }

  /// A post is kept while another one is written, found in the list and deleted there.
  @MainActor
  func testDraftsAreKeptBesideEachOther() {
    let app = XCUIApplication.inEnglish()
    let text = compose(app)
    text.typeText("The first draft")
    addPicture(app, count: 1)
    openMenu(app, with: "Keep this and write another").tap()
    XCTAssertTrue(app.buttons["composer.picture"].firstMatch.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    text.typeText("The second draft")
    XCTAssertEqual(text.value as? String, "The second draft")
    openMenu(app, with: "Drafts (1)").tap()
    let draft = app.buttons["drafts.draft"].firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 5))
    XCTAssertTrue(draft.label.contains("The first draft"), draft.label)
    attach(app, "drafts")
    draft.tap()
    XCTAssertTrue(app.buttons["composer.picture"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(text.value as? String, "The first draft")

    openMenu(app, with: "Drafts (1)").tap()
    XCTAssertTrue(draft.waitForExistence(timeout: 5))
    XCTAssertTrue(draft.label.contains("The second draft"), draft.label)
    draft.swipeLeft()
    app.buttons["Delete"].firstMatch.tap()
    let confirm = app.alerts["Delete this draft?"].buttons["Delete draft"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    attach(app, "drafts-delete")
    confirm.tap()
    XCTAssertTrue(app.staticTexts["No other drafts"].waitForExistence(timeout: 5))
    app.buttons["drafts.close"].tap()
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    XCTAssertEqual(openComposer(app).value as? String, "", "the deleted draft came back")
  }

  @MainActor
  func testEmojiFromTheSheetAndByTheirName() {
    let app = XCUIApplication.inEnglish()
    let text = compose(app)
    text.typeText("A cat ")
    app.buttons["composer.emoji"].tap()
    XCTAssertTrue(app.buttons["emoji.close"].waitForExistence(timeout: 5))
    let sheet = app.collectionViews.containing(.button, identifier: "emoji.choice").firstMatch
    let cat = app.buttons.matching(NSPredicate(format: "label == 'synthetic_cat'")).firstMatch
    for _ in 0..<4 where !(cat.exists && cat.isHittable) { sheet.swipeUp() }
    attach(app, "emoji-sheet")
    cat.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    let value = NSPredicate(format: "value == %@", "A cat :synthetic_cat:")
    wait(for: [expectation(for: value, evaluatedWith: text)], timeout: 5)
    text.typeText(" and :syn")
    let fish = app.buttons.matching(
      NSPredicate(format: "identifier == 'composer.suggestion' AND label CONTAINS 'synthetic_fish'")
    ).firstMatch
    XCTAssertTrue(fish.waitForExistence(timeout: 5))
    attach(app, "emoji-strip")
    fish.tap()
    XCTAssertEqual(text.value as? String, "A cat :synthetic_cat: and :synthetic_fish:")
    app.buttons["composer.post"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    XCTAssertTrue(row(app, "A cat").waitForExistence(timeout: 5))
    attach(app, "emoji-posted")
  }

  /// One is put behind the others, and whoever wants that is asked for descriptions.
  @MainActor
  func testPicturesAreOrderedAndDescribed() {
    let app = XCUIApplication.inEnglish()
    _ = compose(app)
    app.buttons["composer.cancel"].tap()
    app.openSettings("writing")
    app.turn("settings.remindsOfDescriptions")
    app.closeSettings()
    _ = openComposer(app)
    for count in 1...3 { addPicture(app, count: count) }
    let pictures = app.buttons.matching(identifier: "composer.picture")
    let description = describeFirstPicture(app)

    pictures.element(boundBy: 0).press(
      forDuration: 1, thenDragTo: pictures.element(boundBy: 2), withVelocity: .slow, thenHoldForDuration: 1)
    let moved = NSPredicate { _, _ in pictures.element(boundBy: 0).label != "The first" }
    wait(for: [expectation(for: moved, evaluatedWith: nil)], timeout: 5)
    XCTAssertEqual(pictures.count, 3)
    attach(app, "pictures-ordered")

    app.buttons["composer.post"].tap()
    let alert = app.alerts["2 pictures have no description"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    attach(app, "pictures-reminder")
    alert.buttons["Describe"].tap()
    XCTAssertTrue(description.waitForExistence(timeout: 5))
  }

  /// Whoever signs elsewhere is told how often, before and meanwhile.
  @MainActor
  func testARemoteSignerIsAskedForEachPost() {
    let app = XCUIApplication.inEnglish()
    // Without it the keyboard mostly comes back with the plus, and the button is gone from under the tap.
    let text = compose(app, fixture: "account-signer-messages", ["-AutomaticMinimizationEnabled", "NO"])
    text.typeText("One")
    XCTAssertTrue(app.staticTexts["composer.signerNote"].waitForNonExistence(timeout: 5))
    app.buttons["composer.addPost"].tap()
    text.typeText("Two")
    let note = app.staticTexts["composer.signerNote"]
    XCTAssertTrue(note.waitForExistence(timeout: 5))
    XCTAssertTrue(note.label.contains("asked 2 times"), note.label)
    attach(app, "thread-signer")
    let (post, sending) = (app.buttons["composer.post"], app.navigationBars["Sending 2 of 2…"])
    post.tap()
    // The first tap only brought it back.
    if !sending.waitForExistence(timeout: 4), app.navigationBars["Post 2 of 2"].exists { post.tap() }
    XCTAssertTrue(sending.waitForExistence(timeout: 10))
    attach(app, "thread-sending")
    XCTAssertTrue(text.waitForNonExistence(timeout: 10))
  }

  /// In Japanese in the dark, and with the largest text: a thread with a picture leaves room to write.
  @MainActor
  func testAThreadFitsEverywhere() {
    XCUIDevice.shared.appearance = .dark
    for (name, app, size, another, drafts) in [
      (
        "japanese", XCUIApplication.inJapanese(), "UICTContentSizeCategoryL", "下書きに残して新規投稿", "下書き（1件）"
      ),
      (
        "largest", XCUIApplication.inEnglish(), "UICTContentSizeCategoryAccessibilityXXXL",
        "Keep this and write another", "Drafts (1)"
      ),
    ] {
      let text = compose(app, ["-UIPreferredContentSizeCategoryName", size])
      for word in ["One", "Two", "Three"] {
        text.typeText(word)
        if word != "Three" { app.buttons["composer.addPost"].tap() }
      }
      app.buttons["composer.previousPost"].tap()
      addPicture(app, count: 1)
      attach(app, "thread-\(name)")
      XCTAssertGreaterThan(text.frame.height, 40, "no room to write at \(size)")
      XCTAssertGreaterThanOrEqual(text.frame.minY, app.navigationBars.firstMatch.frame.maxY, "too high at \(size)")
      XCTAssertTrue(app.buttons["composer.menu"].isHittable && app.buttons["composer.emoji"].isHittable)
      let keep = openMenu(app, with: another)
      attach(app, "thread-menu-\(name)")
      keep.tap()
      XCTAssertTrue(app.buttons["composer.previousPost"].waitForNonExistence(timeout: 5))
      openMenu(app, with: drafts).tap()
      XCTAssertTrue(app.buttons["drafts.draft"].firstMatch.waitForExistence(timeout: 5))
      attach(app, "drafts-\(name)")
      app.buttons["drafts.close"].tap()
      app.buttons["composer.emoji"].tap()
      XCTAssertTrue(app.buttons["emoji.choice"].firstMatch.waitForExistence(timeout: 5))
      attach(app, "emoji-\(name)")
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

extension ComposerThreadUITests {
  @MainActor
  @discardableResult
  private func describeFirstPicture(_ app: XCUIApplication) -> XCUIElement {
    app.buttons["composer.picture.describe"].firstMatch.tap()
    let description = app.descendants(matching: .any)["picture.description"]
    XCTAssertTrue(description.waitForExistence(timeout: 5))
    description.typeText("The first")
    app.buttons["picture.done"].tap()
    XCTAssertTrue(description.waitForNonExistence(timeout: 5))
    XCTAssertEqual(app.buttons.matching(identifier: "composer.picture").firstMatch.label, "The first")
    return description
  }

  /// A picture of the draft full screen: its description comes with the buttons, and a finger takes it away.
  @MainActor
  func testAPictureOfADraftIsLookedAt() {
    let app = XCUIApplication.inEnglish()
    _ = compose(app)
    for count in 1...2 { addPicture(app, count: count) }
    describeFirstPicture(app)
    let pictures = app.buttons.matching(identifier: "composer.picture")
    pictures.element(boundBy: 0).tap()
    let viewer = app.descendants(matching: .any)["media.viewer"]
    XCTAssertTrue(viewer.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    let picture = app.images["media.viewer.picture"]
    XCTAssertTrue(picture.waitForExistence(timeout: 5))
    attach(app, "pictures-viewer")
    picture.tap()
    let close = app.buttons["media.viewer.close"]
    XCTAssertTrue(close.waitForExistence(timeout: 5))
    XCTAssertTrue(app.descendants(matching: .any)["media.viewer.alt"].firstMatch.label.contains("The first"))
    attach(app, "pictures-viewer-buttons")
    close.tap()
    XCTAssertTrue(viewer.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    // A finger takes the picture away, and not the composer with it.
    pictures.element(boundBy: 1).tap()
    XCTAssertTrue(picture.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    let middle = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
    middle.press(
      forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 260)), withVelocity: .slow,
      thenHoldForDuration: 0.5)
    XCTAssertTrue(viewer.waitForNonExistence(timeout: 5))
    XCTAssertEqual(pictures.count, 2)
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
  }

  /// No room for a draft: the composer says so and does not go on with another one, an alert says it once more, and the
  /// text is still there.
  @MainActor
  func testAFullDeviceSaysThatTheDraftIsNotSaved() {
    for (name, app, size, another, title) in [
      (
        "english", XCUIApplication.inEnglish(), "UICTContentSizeCategoryL", "Keep this and write another",
        "The draft was not saved"
      ),
      (
        "japanese", XCUIApplication.inJapanese(), "UICTContentSizeCategoryL", "下書きに残して新規投稿", "下書きを保存できませんでした"
      ),
      (
        "largest", XCUIApplication.inEnglish(), "UICTContentSizeCategoryAccessibilityXXXL",
        "Keep this and write another", "The draft was not saved"
      ),
    ] {
      XCUIDevice.shared.appearance = name == "japanese" ? .dark : .light
      let text = compose(app, fixture: "account-writer-full", ["-UIPreferredContentSizeCategoryName", size])
      text.typeText("A long text")
      let problem = app.descendants(matching: .any)["composer.problem"]
      XCTAssertTrue(problem.waitForExistence(timeout: 5))
      attach(app, "full-\(name)")
      openMenu(app, with: another).tap()
      _ = XCTWaiter().wait(for: [expectation(description: "a while")], timeout: 1)
      XCTAssertEqual(text.value as? String, "A long text")
      XCTAssertTrue(problem.waitForExistence(timeout: 5))
      app.buttons["composer.cancel"].tap()
      let alert = app.alerts[title]
      XCTAssertTrue(alert.waitForExistence(timeout: 5))
      attach(app, "full-closed-\(name)")
      alert.buttons["OK"].tap()
      XCTAssertEqual(openComposer(app).value as? String, "A long text")
      app.terminate()
    }
  }

  /// A reply from another account, closed before anything of it was saved. The alert comes once the composer is gone, with
  /// that account's name, and the text is still there.
  @MainActor
  func testADraftOfAnotherAccountThatIsNotSavedIsTold() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-full"]
    app.launch()
    let reply = app.buttons.matching(identifier: "row.action.reply").firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 10))
    for isAgain in [false, true] {
      reply.press(forDuration: 1)
      app.buttons["Reply from Second Example"].tap()
      let text = app.descendants(matching: .any)["composer.text"]
      XCTAssertTrue(text.waitForExistence(timeout: 5))
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
      if isAgain { XCTAssertEqual(text.value as? String, "Quick") } else { text.typeText("Quick") }
      app.buttons["composer.cancel"].tap()
      let alert = app.alerts["A draft from Second Example was not saved"]
      XCTAssertTrue(alert.waitForExistence(timeout: 5))
      attach(app, "full-another-\(isAgain)")
      alert.buttons["OK"].tap()
      XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
    }
  }
}
