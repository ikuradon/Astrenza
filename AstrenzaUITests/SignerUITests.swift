import NostrTestSupport
import XCTest

/// Writing with a remote signer (docs/spec.md, "Signing in"): the synthetic one (`FixtureSigner`), in the app's own
/// process. No network.
final class SignerUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testASignerIsConnectedAsksToWaitAndIsDisconnected() {
    XCUIDevice.shared.appearance = .light
    let app = launch()
    connect(app, attached: "signer-light")

    app.buttons["home.compose"].tap()
    let text = app.textViews["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    text.typeText("Signed by a remote signer")
    app.buttons["composer.post"].tap()
    XCTAssertTrue(element(app, "signer.waiting").waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["composer.cancel"].isEnabled)
    attach(app, "signer-light-waiting")
    XCTAssertTrue(text.waitForNonExistence(timeout: 10))
    let post = app.cells.containing(NSPredicate(format: "label CONTAINS 'Signed by a remote signer'")).firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 10))

    // A page of the signer opens only after the question about it.
    app.buttons["row.action.react"].firstMatch.tap()
    XCTAssertTrue(element(app, "signer.page").waitForExistence(timeout: 5))
    attach(app, "signer-light-page")
    let alert = app.alerts.firstMatch
    let decline = app.buttons["signer.page.decline"]
    // The first half second takes no taps.
    Thread.sleep(forTimeInterval: 1)
    decline.tap()
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    attach(app, "signer-light-declined")
    alert.buttons["OK"].tap()

    app.openSettings("signing")
    XCTAssertTrue(element(app, "settings.signer").waitForExistence(timeout: 5))
    let answers = NSPredicate(format: "label CONTAINS 'The signer answers'")
    let condition = element(app, "settings.signer.condition")
    XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: answers, evaluatedWith: condition)], timeout: 10), .completed)
    attach(app, "signer-light-settings")
    app.buttons["settings.signer.disconnect"].tap()
    let disconnect = app.buttons.matching(
      NSPredicate(format: "label == %@ AND identifier != %@", "Disconnect", "settings.signer.disconnect")
    ).firstMatch
    let question = app.staticTexts["Disconnect the signer?"]
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    attach(app, "signer-light-disconnect")
    disconnect.tap()
    XCTAssertTrue(app.buttons["settings.connectSigner"].waitForExistence(timeout: 5))
    attach(app, "signer-light-disconnected")
  }

  /// The private part of the mute list, which the signer decrypts after a while.
  @MainActor
  func testTheMutesSayThatTheSignerWasAsked() {
    let app = launch()
    connect(app, attached: "signer-mutes")
    app.openSettings("mutes")
    let waiting = element(app, "mutes.privateUnread")
    for _ in 0..<3 where !waiting.exists { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(waiting.waitForExistence(timeout: 5))
    XCTAssertTrue(waiting.label.contains("was asked"))
    app.swipeUp()
    attach(app, "signer-mutes-asked")
    let item = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'surprise'")).firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 40))
    XCTAssertTrue(waiting.waitForNonExistence(timeout: 5))
  }

  /// The same screens in the dark and with a very large text.
  @MainActor
  func testTheSignersScreensInTheDarkWithALargeText() {
    XCUIDevice.shared.appearance = .dark
    // Also after a failure, which ends the test where it is.
    addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    let app = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
    connect(app, attached: "signer-dark")
    app.buttons["row.action.react"].firstMatch.tap()
    XCTAssertTrue(element(app, "signer.page").waitForExistence(timeout: 5))
    attach(app, "signer-dark-page")
    // The first half second takes no taps.
    Thread.sleep(forTimeInterval: 1)
    app.buttons["signer.page.open"].tap()
    app.closePage(bySwipe: true) { attach(app, "signer-dark-page-open") }
    app.openSettings("signing")
    XCTAssertTrue(element(app, "settings.signer").waitForExistence(timeout: 5))
    attach(app, "signer-dark-settings")
  }

  /// The page opens over the composer too, and the text and its keyboard are there again afterwards.
  @MainActor
  func testAPageOfTheSignerLeavesTheComposerAsItWas() {
    let app = launch(["-AutomaticMinimizationEnabled", "NO"])
    connect(app, attached: "signer-composer")
    app.buttons["row.action.react"].firstMatch.tap()
    XCTAssertTrue(element(app, "signer.page").waitForExistence(timeout: 5))
    app.buttons["home.compose"].tap()
    let text = app.textViews["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    text.typeText("Written before")
    // Typing can hide the keyboard of a simulator all the same, and a touch brings it back.
    text.tap()
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
    let open = app.buttons["signer.page.open"].firstMatch
    XCTAssertTrue(open.waitForExistence(timeout: 5))
    Thread.sleep(forTimeInterval: 1)
    attach(app, "signer-composer-page")
    open.tap()
    app.closePage(bySwipe: true) {
      XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
      attach(app, "signer-composer-page-open")
    }
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "the keyboard is not back")
    Thread.sleep(forTimeInterval: 1)
    attach(app, "signer-composer-page-closed")
    app.typeText(" and after")
    XCTAssertEqual(text.value as? String, "Written before and after")
  }

  /// The address of a signer on this iPhone, while its app does not run.
  @MainActor
  func testASignerOnThisIPhoneThatDoesNotAnswerSaysWhatToDo() {
    addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    let large = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    for isLight in [true, false] {
      XCUIDevice.shared.appearance = isLight ? .light : .dark
      let app = launch(isLight ? [] : large)
      let field = app.textFields["entry.field"]
      XCTAssertTrue(field.waitForExistence(timeout: 10))
      field.tap()
      // Nobody listens on port 1.
      let signer = TestSigner(label: "signer-own").publicKey.hex
      field.typeText("bunker://\(signer)?relay=wss%3A%2F%2F127.0.0.1%3A1&secret=abc\n")
      let problem = element(app, "entry.problem")
      XCTAssertTrue(problem.waitForExistence(timeout: 20))
      XCTAssertTrue(problem.label.contains("on this iPhone does not answer"), problem.label)
      if !isLight { app.swipeUp() }
      attach(app, isLight ? "signer-here-light" : "signer-here-dark")
    }
  }

  /// From the entry screen to Home, the signer's app on this phone taking the code's address.
  @MainActor
  private func connect(_ app: XCUIApplication, attached name: String) {
    let connect = app.buttons["entry.connectSigner"]
    XCTAssertTrue(connect.waitForExistence(timeout: 10))
    attach(app, "\(name)-entry")
    if !connect.isHittable { app.swipeUp() }
    connect.tap()
    XCTAssertTrue(element(app, "signer.code").waitForExistence(timeout: 5))
    attach(app, "\(name)-code")
    // Behind another app, as while the user looks for the signer.
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
    app.activate()
    let again = element(app, "signer.openAgain")
    XCTAssertTrue(again.waitForExistence(timeout: 5))
    if !again.isHittable { app.swipeUp(velocity: .slow) }
    attach(app, "\(name)-code-again")
    let open = app.buttons["signer.open"]
    for _ in 0..<4 where !open.exists || !open.isHittable { app.swipeUp() }
    attach(app, "\(name)-code-end")
    open.tap()
    XCTAssertTrue(element(app, "entry.key").waitForExistence(timeout: 10))
    let confirm = app.buttons["entry.confirm"]
    _ = confirm.waitForExistence(timeout: 5)
    for _ in 0..<4 where !confirm.exists || !confirm.isHittable { app.swipeUp() }
    attach(app, "\(name)-found")
    confirm.tap()
    XCTAssertTrue(app.buttons["row.action.react"].firstMatch.waitForExistence(timeout: 15))
  }

  @MainActor
  private func launch(_ arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "entry"] + arguments
    app.launch()
    return app
  }

  @MainActor
  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
