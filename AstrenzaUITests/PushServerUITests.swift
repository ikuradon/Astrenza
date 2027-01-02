import XCTest

/// A push server (docs/spec.md, "Notifications") on a synthetic account, with made-up servers, a made-up bridge and a
/// made-up Apple in the app's process (`FixturePushServer`). No network.
final class PushServerUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// Chosen as the way, found at a relay, read, turned on, and turned off again.
  @MainActor
  func testAServerOfARelayIsTurnedOnAndOff() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-push"]
    app.launch()
    app.openSettings("alerts")
    let choice = app.descendants(matching: .any)["Push server"].firstMatch
    XCTAssertTrue(choice.waitForExistence(timeout: 5))
    choice.tap()
    let question = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    if question.waitForExistence(timeout: 3) {
      question.buttons.element(boundBy: question.buttons.count - 1).tap()
      XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    }
    let account = app.buttons["settings.pushServers"].firstMatch
    XCTAssertTrue(account.waitForExistence(timeout: 5))
    attach(app, "push-way")
    account.tap()

    let server = app.buttons.matching(identifier: "settings.pushServer")
      .matching(NSPredicate(format: "label CONTAINS 'For relay.example.com'")).firstMatch
    XCTAssertTrue(server.waitForExistence(timeout: 10))
    XCTAssertTrue(server.looks(for: 10) { server.label.contains("Off") })
    attach(app, "push-servers")
    server.tap()

    let turnOn = app.buttons["push.turnOn"]
    // Below everything it does and learns.
    XCTAssertTrue(app.descendants(matching: .any)["push.watched"].firstMatch.waitForExistence(timeout: 10))
    attach(app, "push-before")
    for _ in 0..<4 where !turnOn.isHittable { app.swipeUp() }
    attach(app, "push-before-end")
    turnOn.tap()
    XCTAssertTrue(app.descendants(matching: .any)["push.step"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "push-step")
    XCTAssertTrue(app.descendants(matching: .any)["push.state"].firstMatch.waitForExistence(timeout: 15))
    attach(app, "push-on")
    let turnOff = app.buttons["push.turnOff"]
    turnOff.tap()
    XCTAssertTrue(turnOff.waitForNonExistence(timeout: 10))
    attach(app, "push-off-again")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    (attachment.name, attachment.lifetime) = (name, .keepAlways)
    add(attachment)
  }
}
