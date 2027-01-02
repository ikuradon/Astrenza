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

  /// Turned on, set for an account, a notification for the account not shown, and the tap on it. Then somebody's new
  /// posts, from the menu of their profile, which says what it does.
  @MainActor
  func testANotificationOpensThePostOfItsAccount() {
    let app = launch()
    openPage(app)
    // The app is not built for push here, and says so.
    XCTAssertTrue(app.staticTexts["alerts.noPush"].waitForExistence(timeout: 5))
    attach("alerts-off")
    turnOn(app)
    attach("alerts-on")
    bringTheTest(app)
    app.buttons.matching(identifier: "settings.accountAlerts").element(boundBy: 1).tap()
    XCTAssertTrue(app.switches["alerts.isOn"].waitForExistence(timeout: 5))
    app.turn("alerts.reaction")
    attach("alerts-account")
    app.closeSettings()

    XCUIDevice.shared.press(.home)
    let reply = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'Example Person 134 replied to you' AND label CONTAINS %@", Self.second)
    ).firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 60), springboard.debugDescription)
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
    app.closeSettings()

    let author = app.buttons.matching(identifier: "row.name")
      .matching(NSPredicate(format: "label CONTAINS 'Example Author'")).firstMatch
    XCTAssertTrue(author.waitForExistence(timeout: 5))
    author.tap()
    let (menu, bell) = (app.buttons["profile.menu"], app.buttons["profile.hasBell"])
    let entry = app.buttons["profile.bell"]
    XCTAssertTrue(menu.waitForExistence(timeout: 5))
    menu.tap()
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    XCTAssertEqual(entry.label, "Notify me of new posts")
    entry.tap()
    XCTAssertTrue(bell.waitForExistence(timeout: 5))
    attach("alerts-bell")
    menu.tap()
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    XCTAssertEqual(entry.label, "Stop notifying me of new posts")
    entry.tap()
    XCTAssertTrue(bell.waitForNonExistence(timeout: 5))
  }

  /// A name typed in the profile editor outlives a tap for the other account, whose post comes once the editor is left.
  @MainActor
  func testATapWaitsForWhatIsWritten() {
    let app = launch()
    openPage(app)
    turnOn(app)
    bringTheTest(app)
    // Of the two only the first is told of.
    app.buttons.matching(identifier: "settings.accountAlerts").element(boundBy: 1).tap()
    app.turn("alerts.isOn")
    app.closeSettings()
    app.buttons["home.accounts"].tap()
    let other = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", Self.second)).firstMatch
    XCTAssertTrue(other.waitForExistence(timeout: 5))
    other.tap()
    // The tabs are the other account's from here on.
    let accounts = app.buttons["home.accounts"]
    XCTAssertTrue(accounts.looks(for: 10) { (accounts.value as? String ?? "").contains(Self.second) })
    app.tabBars.buttons["Profile"].tap()
    XCTAssertTrue(app.buttons["profile.edit"].waitForExistence(timeout: 10))
    app.buttons["profile.edit"].tap()
    let name = app.textFields["editor.name"]
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    name.tap()
    name.typeText("Typed before the tap")

    XCUIDevice.shared.press(.home)
    let reply = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'Example Person 133 replied to you'")
    ).firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 60), springboard.debugDescription)
    sleep(1)
    reply.tap()
    let post = app.navigationBars["Post"]
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    XCTAssertFalse(post.waitForExistence(timeout: 3))
    XCTAssertEqual(name.value as? String, "Typed before the tap")
    attach("alerts-writing-stays")
    app.buttons["editor.cancel"].tap()
    let discard = app.buttons["Discard changes"].firstMatch
    XCTAssertTrue(discard.waitForExistence(timeout: 5))
    discard.tap()
    XCTAssertTrue(post.waitForExistence(timeout: 10))
    attach("alerts-opened-after-writing")
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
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

  /// The test notification of the settings. A phone that was just started takes up to a minute for its first one, and
  /// before iOS has said that they are allowed nothing is news.
  @MainActor
  private func bringTheTest(_ app: XCUIApplication) {
    let button = app.buttons["alerts.test"]
    XCTAssertTrue(button.waitForExistence(timeout: 5))
    button.tap()
    let test = springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS 'Test notification'")).firstMatch
    XCTAssertTrue(test.waitForExistence(timeout: 90))
    attach("alerts-test")
    test.swipeUp()
    XCTAssertTrue(test.waitForNonExistence(timeout: 10))
  }

  /// iOS asks once for each installation of the app, in the language of the phone.
  @MainActor
  private func turnOn(_ app: XCUIApplication) {
    let choice = app.descendants(matching: .any)["iOS wakes Astrenza"].firstMatch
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
