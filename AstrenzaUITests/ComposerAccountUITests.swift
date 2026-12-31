import XCTest

/// Another account chosen in the composer (docs/spec.md, "The composer"), on the fixture with two accounts that sign. No
/// network.
final class ComposerAccountUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func compose(_ app: XCUIApplication, size: String = "L") -> XCUIElement {
    app.launchArguments += [
      "-AstrenzaAccountFixture", "account-writer-rows", "-UIPreferredContentSizeCategoryName",
      "UICTContentSizeCategory\(size)", "-AutomaticMinimizationEnabled", "NO",
    ]
    app.launch()
    XCTAssertTrue(app.buttons["home.compose"].waitForExistence(timeout: 20))
    return open(app)
  }

  @MainActor
  private func open(_ app: XCUIApplication) -> XCUIElement {
    app.buttons["home.compose"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    return text
  }

  /// From the pill and from the avatar: the words stay, and nothing jumps, neither while the menu is open nor after it.
  @MainActor
  func testTheAccountIsChangedWhileWriting() {
    let app = XCUIApplication.inEnglish()
    let text = compose(app)
    text.typeText("Some words")
    let (pill, post) = (app.buttons["composer.account"], app.buttons["composer.post"])
    XCTAssertTrue(pill.waitForExistence(timeout: 5))
    let first = pill.value as? String
    XCTAssertNotEqual(first, "Second Example")
    // The keyboard has its bar of words again after the typing.
    sleep(1)
    let (place, top) = (post.frame, text.frame.minY)
    // iOS mostly takes that bar away while a menu is open, and the sheet stands on the keyboard (decision 0016).
    let bar: CGFloat = 28
    attach(app, "account-pill")

    let second = app.buttons["Second Example"]
    // It takes a tap up to both its edges, and the handle over it ends there.
    XCTAssertGreaterThan(pill.frame.height, 41, "a low composer is drawn at 96 percent")
    XCTAssertLessThanOrEqual(app.buttons["composer.height"].frame.maxY, pill.frame.minY + 1)
    pill.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1)).withOffset(CGVector(dx: 0, dy: -2)).tap()
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.2)).tap()
    XCTAssertTrue(second.waitForNonExistence(timeout: 5))
    sleep(1)
    pill.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 2)).tap()
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "account-menu")
    XCTAssertEqual(text.frame.minY, top, accuracy: bar, "the sheet moved under the menu")
    second.tap()
    XCTAssertTrue(pill.waits(forValue: "Second Example"))
    attach(app, "account-changing")
    sleep(1)
    attach(app, "account-changed")
    XCTAssertEqual(post.frame, place)
    XCTAssertEqual(text.frame.minY, top)
    text.typeText(" and more")
    XCTAssertEqual(text.value as? String, "Some words and more")

    // The typing of a test sends the keyboard away for a moment, and it would come back over the menu.
    sleep(3)
    XCTAssertEqual(post.frame, place)
    // The avatar stands left of the text.
    text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: -30, dy: 24)).tap()
    let back = app.buttons[first ?? ""]
    XCTAssertTrue(back.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "account-avatar-menu")
    XCTAssertTrue(back.isHittable)
    XCTAssertEqual(text.frame.minY, top, accuracy: bar, "the sheet moved under the menu")
    back.tap()
    XCTAssertTrue(pill.waits(forValue: first ?? ""))
    XCTAssertEqual(text.value as? String, "Some words and more")
  }

  /// The plus stands in the row on the keyboard, and the avatar has only the line of the thread under it. The draft comes
  /// back with the account it was left with.
  @MainActor
  func testAThreadIsWrittenFromAnotherAccount() {
    let app = XCUIApplication.inEnglish()
    let text = compose(app)
    let plus = app.buttons["composer.addPost"]
    XCTAssertTrue(plus.exists && !plus.isEnabled)
    XCTAssertGreaterThan(plus.frame.minX, app.buttons["composer.hashtag"].frame.maxX)
    text.typeText("One")
    let pill = app.buttons["composer.account"]
    pill.tap()
    app.buttons["Second Example"].tap()
    XCTAssertTrue(pill.waits(forValue: "Second Example"))
    plus.tap()
    XCTAssertTrue(app.navigationBars["Post 2 of 2"].waitForExistence(timeout: 5))
    text.typeText("Two")
    app.buttons["composer.previousPost"].tap()
    XCTAssertTrue(app.navigationBars["Post 1 of 2"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "account-thread")
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    let again = open(app)
    XCTAssertTrue(pill.waits(forValue: "Second Example"))
    XCTAssertEqual(again.value as? String, "Two")
    app.buttons["composer.post"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 10))
    XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
    // The next one begins with the account shown.
    XCTAssertEqual(open(app).value as? String, "")
    XCTAssertNotEqual(pill.value as? String, "Second Example")
  }

  @MainActor
  func testThePillFitsEverywhere() {
    XCUIDevice.shared.appearance = .dark
    for (name, app, size) in [
      ("japanese", XCUIApplication.inJapanese(), "L"), ("largest", XCUIApplication.inEnglish(), "AccessibilityXXXL"),
    ] {
      let text = compose(app, size: size)
      text.typeText("One\nTwo")
      XCTAssertGreaterThan(text.frame.height, 60, "no room to write at \(size)")
      app.buttons["composer.account"].tap()
      let second = app.buttons["Second Example"]
      XCTAssertTrue(second.waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "account-menu-\(name)")
      second.tap()
      XCTAssertTrue(second.waitForNonExistence(timeout: 5))
      sleep(1)
      attach(app, "account-\(name)")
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

extension XCUIElement {
  @MainActor
  fileprivate func waits(forValue value: String) -> Bool {
    let isThere = NSPredicate(format: "value == %@", value)
    return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: isThere, object: self)], timeout: 5) == .completed
  }
}
