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
  }

  /// Somebody is chosen on their profile while notifications are off, which it says; then their new post comes.
  @MainActor
  func testANewPostOfSomebodyChosen() {
    let app = launch(.inEnglish())
    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("author 9")
    app.descendants(matching: .any)["search.person"].firstMatch.tap()
    let menu = app.buttons["profile.menu"]
    XCTAssertTrue(menu.waitForExistence(timeout: 5))
    menu.tap()
    XCTAssertTrue(app.buttons["profile.bell"].waitForExistence(timeout: 5))
    attach("alerts-profile-menu")
    app.buttons["profile.bell"].tap()
    let alert = app.alerts["Notifications are off"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    attach("alerts-bell-off")
    alert.buttons["Open Settings"].tap()
    turnOn(app, "iOS wakes Astrenza")
    bringTheTest(app)
    app.closeSettings()
    XCTAssertTrue(app.buttons["profile.hasBell"].waitForExistence(timeout: 5))
    attach("alerts-bell")

    XCUIDevice.shared.press(.home)
    let post = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'posted' AND label CONTAINS 'A synthetic post that came'")
    ).firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 60), springboard.debugDescription)
    sleep(1)
    attach("alerts-new-post")
    post.tap()
    XCTAssertTrue(app.navigationBars["Post"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.tabBars.buttons["Mentions"].isSelected)
    attach("alerts-new-post-opened")

    app.tabBars.buttons["Home"].tap()
    openPage(app)
    app.buttons.matching(identifier: "settings.accountAlerts").firstMatch.tap()
    let person = app.descendants(matching: .any)["alerts.person"].firstMatch
    for _ in 0..<4 where !person.isHittable { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(person.isHittable)
    attach("alerts-people")
    app.buttons["alerts.removePerson"].firstMatch.tap()
    XCTAssertTrue(person.waitForNonExistence(timeout: 5))
    attach("alerts-nobody")
  }

  /// A name typed in the profile editor outlives a tap for the other account, whose post comes once the editor is left.
  /// A sheet nothing is written in makes way at once, and so does a web page.
  @MainActor
  func testATapWaitsForWhatIsWrittenAndClosesOtherSheets() {
    let app = launch(.inEnglish())
    openPage(app)
    turnOn(app, "iOS wakes Astrenza")
    bringTheTest(app)
    // Of the two only the first is told of.
    app.buttons.matching(identifier: "settings.accountAlerts").element(boundBy: 1).tap()
    app.turn("alerts.isOn")
    app.closeSettings()
    app.buttons["home.accounts"].tap()
    let other = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", Self.second)).firstMatch
    XCTAssertTrue(other.waitForExistence(timeout: 5))
    other.tap()
    app.tabBars.buttons["Profile"].tap()
    XCTAssertTrue(app.buttons["profile.edit"].waitForExistence(timeout: 10))
    app.buttons["profile.edit"].tap()
    let name = app.textFields["editor.name"]
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    name.tap()
    name.typeText("Typed before the tap")

    let post = app.navigationBars["Post"]
    tapTheReply()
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

    app.buttons["row.action.more"].firstMatch.tap()
    app.buttons["Relays"].firstMatch.tap()
    let done = app.buttons["postRelays.done"]
    XCTAssertTrue(done.waitForExistence(timeout: 5))
    tapTheReply()
    XCTAssertTrue(done.waitForNonExistence(timeout: 10))
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    XCTAssertTrue(app.tabBars.buttons["Mentions"].isSelected)
    attach("alerts-sheet-made-way")

    // So does a web page, which is no sheet of the app's.
    app.tabBars.buttons["Home"].tap()
    let link = app.links.matching(NSPredicate(format: "label BEGINSWITH 'news.example.com/'")).firstMatch
    for _ in 0..<15 where !link.exists || !link.isHittable { app.swipeUp(velocity: .slow) }
    link.tap()
    let page = app.descendants(matching: .any)["TopBrowserBar"].firstMatch
    XCTAssertTrue(page.waitForExistence(timeout: 10))
    tapTheReply()
    XCTAssertTrue(page.waitForNonExistence(timeout: 10))
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    attach("alerts-web-page-made-way")
  }

  /// Leaves the app and taps what comes for the first account.
  @MainActor
  private func tapTheReply() {
    XCUIDevice.shared.press(.home)
    let reply = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'Example Person 133 replied to you'")
    ).firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 60), springboard.debugDescription)
    sleep(1)
    reply.tap()
  }

  /// Only its signer opens the messages of this account, and that is not asked in the background.
  @MainActor
  func testMessagesWithARemoteSigner() {
    let app = launch(.inEnglish(), "account-signer-messages")
    openPage(app)
    turnOn(app, "iOS wakes Astrenza")
    app.buttons.matching(identifier: "settings.accountAlerts").firstMatch.tap()
    let row = app.descendants(matching: .any)["alerts.noMessages"].firstMatch
    for _ in 0..<4 where !row.isHittable { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(row.isHittable)
    XCTAssertTrue(app.switches["alerts.message"].waitForNonExistence(timeout: 5))
    attach("alerts-remote-signer")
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
    // The one with a key, which can have messages.
    let account = app.buttons.matching(identifier: "settings.accountAlerts").element(boundBy: 1)
    attach("alerts-\(name)")
    app.swipeUp()
    attach("alerts-\(name)-below")
    account.tap()
    XCTAssertTrue(app.switches["alerts.isOn"].waitForExistence(timeout: 5))
    attach("alerts-\(name)-account")
    var hasMessages = false
    for part in 1...3 {
      app.swipeUp()
      hasMessages = hasMessages || app.switches["alerts.message"].exists
      attach("alerts-\(name)-account-below-\(part)")
    }
    XCTAssertTrue(hasMessages)
  }

  @MainActor
  private func launch(_ app: XCUIApplication, _ mode: String = "account-alerts") -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", mode]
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
