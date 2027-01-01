import XCTest

/// Writing on the fixture account whose key is on the device (`-AstrenzaAccountFixture account-writer`): the composer
/// from Home's button, and what a read-only account is told. No network; the key is the number 1.
final class WritingUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(_ fixture: String, _ arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture] + arguments
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// Opens the composer, whose text takes what is typed at once.
  @MainActor
  private func compose(_ app: XCUIApplication) -> XCUIElement {
    app.buttons["home.compose"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard is not up")
    return text
  }

  @MainActor
  func testANewPostShowsInHomeAndLeavesNoDraft() {
    let app = launch("account-writer")
    let text = compose(app)
    XCTAssertFalse(app.buttons["composer.post"].isEnabled)
    text.typeText("A post from the composer")
    app.buttons["composer.post"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    XCTAssertTrue(element(app, containing: "A post from the composer").waitForExistence(timeout: 5))
    XCTAssertFalse((compose(app).value as? String ?? "").contains("A post from the composer"))
  }

  /// Cancel keeps the text, and so does swiping the sheet down.
  @MainActor
  func testAClosedComposerKeepsItsTextAsTheDraft() {
    let app = launch("account-writer")
    compose(app).typeText("Not finished")
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.text"].waitForNonExistence(timeout: 5))
    let text = compose(app)
    XCTAssertEqual(text.value as? String, "Not finished")
    text.typeText(" yet")
    let bar = app.navigationBars["New post"]
    bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
      .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
    XCTAssertTrue(text.waitForNonExistence(timeout: 5), "the sheet did not go down")
    XCTAssertEqual(compose(app).value as? String, "Not finished yet")
  }

  /// The text scrolls above the keyboard, however long it is.
  @MainActor
  func testALongTextStaysAboveTheKeyboard() {
    let app = launch("account-writer")
    let text = compose(app)
    text.typeText((1...30).map { "Line \($0)" }.joined(separator: "\n"))
    XCTAssertGreaterThan(text.frame.height, 200)
    XCTAssertLessThanOrEqual(text.frame.maxY, app.keyboards.firstMatch.frame.minY)
    XCTAssertTrue(app.buttons["composer.post"].isHittable)
  }

  /// The answered post stands above the text of the full composer, and the reply is one of its conversation.
  @MainActor
  func testAReplyIsWrittenUnderThePostItAnswers() {
    let app = launch("account-writer")
    // The fixture's newest post.
    let answered = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "Synthetic note 39:")).firstMatch
    XCTAssertTrue(answered.waitForExistence(timeout: 5))
    answered.buttons["row.action.reply"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    app.buttons["composer.height"].tap()
    let shown = app.descendants(matching: .any)["composer.answered"]
    // The composer is there first, and reads the post meanwhile.
    let isRead = expectation(for: NSPredicate(format: "label CONTAINS %@", "Synthetic note 39:"), evaluatedWith: shown)
    XCTAssertEqual(XCTWaiter.wait(for: [isRead], timeout: 5), .completed, shown.label)
    XCTAssertLessThan(shown.frame.maxY, text.frame.minY)
    XCTAssertEqual(app.buttons["composer.people"].label, "Tells Example Author 5")
    text.typeText("A reply from the composer")
    app.buttons["composer.post"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    XCTAssertTrue(element(app, containing: "A reply from the composer").waitForExistence(timeout: 5))
  }

  @MainActor
  func testAReadOnlyAccountIsToldWhatItNeeds() {
    let app = launch("account")
    app.buttons["home.compose"].tap()
    let alert = app.alerts["Read-only account"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.buttons["Open Settings"].tap()
    XCTAssertTrue(app.secureTextFields["settings.key"].waitForExistence(timeout: 5))
    // The key of another account than the one open.
    app.secureTextFields["settings.key"].tap()
    app.secureTextFields["settings.key"].typeText("nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqsmhltgl\n")
    XCTAssertTrue(app.descendants(matching: .any)["settings.keyProblem"].waitForExistence(timeout: 5))
  }

  /// Removed after a question, added again, and nothing of it left in the field after that.
  @MainActor
  func testTheKeyIsRemovedAndAddedInSettings() {
    let app = launch("account-writer")
    app.openSettings("signing")
    let remove = app.buttons["settings.removeKey"]
    let confirm = app.buttons.matching(
      NSPredicate(format: "label == %@ AND identifier != %@", "Remove private key", "settings.removeKey")
    ).firstMatch
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    remove.tap()
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    confirm.tap()
    let field = app.secureTextFields["settings.key"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    let empty = field.value as? String
    field.tap()
    field.typeText("nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqsmhltgl\n")
    XCTAssertTrue(app.descendants(matching: .any)["settings.hasKey"].waitForExistence(timeout: 5))
    remove.tap()
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    confirm.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, empty, "the removed key is still in the field")
  }

  /// One relay after the other; the button that opens the composer stays where it is.
  @MainActor
  func testARelaysQuestionIsAnsweredOnHome() {
    let app = launch("account-writer-question")
    let question = app.descendants(matching: .any)["home.relayQuestion"]
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    XCTAssertTrue(question.label.contains("relay.example.com wants to know who is reading"))
    let button = app.buttons["home.compose"].frame
    sleep(1)
    app.buttons["home.relayQuestion.allow"].tap()
    XCTAssertTrue(element(app, containing: "relay.example.org wants to know").waitForExistence(timeout: 5))
    sleep(1)
    app.buttons["home.relayQuestion.deny"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    XCTAssertEqual(app.buttons["home.compose"].frame, button)
  }

  /// A private key leaves the field as soon as it is whole, and the account it opens can write.
  @MainActor
  func testAPrivateKeyOpensAnAccountThatCanWrite() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "entry"]
    app.launch()
    let field = app.textFields["entry.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    let key = "nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqsmhltgl"
    field.typeText(String(key.dropLast()))
    XCTAssertEqual(field.value as? String, "Private key, hidden")
    field.typeText(String(key.suffix(1)))
    XCTAssertTrue(app.descendants(matching: .any)["entry.key"].waitForExistence(timeout: 5))
    XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.debugDescription.contains("nsec1q"), "the private key is on the screen")
    app.buttons["entry.clearKey"].firstMatch.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("n")
    XCTAssertEqual(field.value as? String, "n", "the forgotten key is still in the field")
    field.typeText(String(key.dropFirst()))
    XCTAssertTrue(app.descendants(matching: .any)["entry.key"].waitForExistence(timeout: 5))
    app.buttons["entry.lookUp"].tap()
    let confirm = app.buttons["entry.confirm"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    XCTAssertEqual(confirm.label, "Read and write with this account")
    confirm.tap()
    XCTAssertTrue(app.buttons["home.compose"].waitForExistence(timeout: 10))
    app.buttons["home.compose"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.text"].waitForExistence(timeout: 5))
  }
}
