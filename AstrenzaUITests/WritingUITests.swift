import XCTest

/// Writing on the fixture account whose key is on the device (`-AstrenzaAccountFixture account-writer`): the composer
/// from Home's button, the key, and what a read-only account is told. No network; the key is the number 1.
final class WritingUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(_ fixture: String) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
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

  /// At the composer's button, at the editor of its profile and on the page of its relays.
  @MainActor
  func testAReadOnlyAccountIsToldWhatItNeeds() {
    let app = launch("account")
    app.buttons["home.compose"].tap()
    let alert = app.alerts["Read-only account"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.buttons["Open Settings"].tap()
    // At the page that is meant, with the account's own above it.
    let key = app.secureTextFields["settings.key"]
    XCTAssertTrue(key.waitForExistence(timeout: 5))
    app.backToSettings()
    app.openSettings("ownRelays")
    XCTAssertTrue(app.descendants(matching: .any)["relays.readOnly"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.textFields["relays.new"].waitForNonExistence(timeout: 5))
    app.closeSettings()

    app.tabBars.buttons["Profile"].tap()
    XCTAssertTrue(app.buttons["profile.edit"].waitForExistence(timeout: 5))
    app.buttons["profile.edit"].tap()
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.buttons["Open Settings"].tap()
    XCTAssertTrue(key.waitForExistence(timeout: 5))
    // The key of another account than the one open.
    key.tap()
    key.typeText("nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqsmhltgl\n")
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
