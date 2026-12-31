import XCTest

/// Notifications (docs/spec.md, "Notifications") on two synthetic accounts (`FixtureAccountBackend.looksWhenLeft`): a look
/// for news comes as soon as the app was left, and brings each of them a reply. No network.
final class AlertsUITests: XCTestCase {
  /// The second account has no profile, so its key stands for its name.
  private static let second = "npub10xlxvlh"

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor private var springboard: XCUIApplication {
    XCUIApplication(bundleIdentifier: "com.apple.springboard")
  }

  /// Turned on, set for an account, a notification for the account not shown, and the tap on it.
  @MainActor
  func testANotificationOpensThePostOfItsAccount() {
    let app = launch(.inEnglish())
    openPage(app)
    attach("alerts-off")
    turnOn(app, "iOS wakes Astrenza")
    XCTAssertTrue(app.buttons["alerts.test"].waitForExistence(timeout: 5))
    attach("alerts-on")
    app.buttons.matching(identifier: "settings.accountAlerts").element(boundBy: 1).tap()
    XCTAssertTrue(app.switches["alerts.isOn"].waitForExistence(timeout: 5))
    app.turn("alerts.reaction")
    attach("alerts-account")
    app.closeSettings()

    XCUIDevice.shared.press(.home)
    let reply = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'Example Person 134 replied to you' AND label CONTAINS %@", Self.second)
    ).firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 20), springboard.debugDescription)
    // It comes in from above.
    sleep(1)
    attach("alerts-delivered")
    reply.tap()

    XCTAssertTrue(app.navigationBars["Post"].waitForExistence(timeout: 10))
    let text = NSPredicate(format: "label CONTAINS 'A synthetic reply that came while the app was away.'")
    XCTAssertTrue(app.descendants(matching: .any).matching(text).firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(app.tabBars.buttons["Mentions"].isSelected)
    attach("alerts-opened")
    app.tabBars.buttons["Home"].tap()
    XCTAssertTrue(app.buttons["home.accounts"].waitForExistence(timeout: 5))
    XCTAssertTrue((app.buttons["home.accounts"].value as? String ?? "").contains(Self.second))
    // The look left its time.
    openPage(app)
    XCTAssertTrue(app.staticTexts["alerts.lastLook"].waitForExistence(timeout: 5))
    attach("alerts-last-look")
    app.buttons["alerts.test"].tap()
    let test = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'Test notification'")
    )
    .firstMatch
    XCTAssertTrue(test.waitForExistence(timeout: 10))
    attach("alerts-test")
  }

  /// The two pages in the dark, in Japanese and with a very large text.
  @MainActor
  func testThePagesInTheDarkInJapaneseAndWithLargeText() {
    addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    XCUIDevice.shared.appearance = .dark
    lookOver(launch(.inEnglish()), "iOS wakes Astrenza", "dark")
    XCUIDevice.shared.appearance = .light
    lookOver(launch(.inJapanese()), "iOSがAstrenzaを起動", "japanese")
    let large = XCUIApplication.inJapanese()
    large.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    lookOver(launch(large), "iOSがAstrenzaを起動", "large")
  }

  @MainActor
  private func lookOver(_ app: XCUIApplication, _ way: String, _ name: String) {
    app.openSettings()
    app.swipeUp()
    attach("alerts-\(name)-row")
    openPage(app)
    turnOn(app, way)
    let account = app.buttons.matching(identifier: "settings.accountAlerts").firstMatch
    attach("alerts-\(name)")
    app.swipeUp()
    attach("alerts-\(name)-below")
    account.tap()
    XCTAssertTrue(app.switches["alerts.isOn"].waitForExistence(timeout: 5))
    attach("alerts-\(name)-account")
    app.swipeUp()
    attach("alerts-\(name)-account-below")
  }

  @MainActor
  private func launch(_ app: XCUIApplication) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", "account-alerts"]
    app.launch()
    XCTAssertTrue(app.buttons["home.accounts"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func openPage(_ app: XCUIApplication) {
    app.openSettings("alerts")
    XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
  }

  /// iOS asks once for each installation of the app, in the language of the phone.
  @MainActor
  private func turnOn(_ app: XCUIApplication, _ way: String) {
    let choice = app.descendants(matching: .any)[way].firstMatch
    XCTAssertTrue(choice.waitForExistence(timeout: 5))
    choice.tap()
    let question = springboard.alerts.firstMatch
    if question.waitForExistence(timeout: 3) {
      attach("alerts-question")
      question.buttons.element(boundBy: question.buttons.count - 1).tap()
      XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    }
  }

  /// All of the screen: a notification is not the app's.
  @MainActor
  private func attach(_ name: String) {
    let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    (picture.name, picture.lifetime) = (name, .keepAlways)
    add(picture)
  }
}
