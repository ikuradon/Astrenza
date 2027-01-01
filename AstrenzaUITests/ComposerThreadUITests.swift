import XCTest

/// Threads, drafts and the pictures of the composer (docs/spec.md, "The composer") on the fixture account that writes. Its
/// pictures are synthetic. No network.
final class ComposerThreadUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func compose(_ app: XCUIApplication) -> XCUIElement {
    app.launchArguments += [
      "-AstrenzaAccountFixture", "account-writer-composer", "-AstrenzaFixturePicker", "synthetic",
    ]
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
    let remove = app.openComposerMenu(with: "Remove this post")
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
    app.openComposerMenu(with: "Keep this and write another").tap()
    XCTAssertTrue(app.buttons["composer.picture"].firstMatch.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    text.typeText("The second draft")
    XCTAssertEqual(text.value as? String, "The second draft")
    app.openComposerMenu(with: "Drafts (1)").tap()
    let draft = app.buttons["drafts.draft"].firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 5))
    XCTAssertTrue(draft.label.contains("The first draft"), draft.label)
    attach(app, "drafts")
    draft.tap()
    XCTAssertTrue(app.buttons["composer.picture"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(text.value as? String, "The first draft")

    app.openComposerMenu(with: "Drafts (1)").tap()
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
}

extension XCUIApplication {
  /// Opens the menu at the end of the composer's tools. `entry`: one that stands in it, by what it says: a menu does not
  /// give away more.
  @MainActor
  func openComposerMenu(with entry: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    // Typing into a simulator hides its keyboard, and it comes back after a while: over a menu that is open by then.
    let (menu, keyboard) = (buttons["composer.menu"], keyboards.firstMatch)
    var place = CGRect.zero
    for _ in 0..<10 {
      sleep(1)
      if keyboard.exists, menu.frame.maxY <= keyboard.frame.minY, menu.frame == place { break }
      place = menu.frame
    }
    menu.tap()
    let button = cells.buttons[entry]
    if !button.waitForExistence(timeout: 2) {
      // The largest text shows a part of the entries, mostly the last: back to the first, then on to the last again, and
      // so slowly that none is passed by.
      let entries = collectionViews.allElementsBoundByIndex.last
      for _ in 0..<6 where !button.waitForExistence(timeout: 1) { entries?.swipeDown(velocity: .slow) }
      for _ in 0..<8 where !button.waitForExistence(timeout: 1) { entries?.swipeUp(velocity: .slow) }
    }
    XCTAssertTrue(button.waitForExistence(timeout: 5), "\(entry) is not in the menu", file: file, line: line)
    return button
  }
}
