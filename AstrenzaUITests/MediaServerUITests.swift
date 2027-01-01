import XCTest

/// The preview server (docs/spec.md, "Preview server") on a fixture account, with a made-up server in the app
/// (`FixtureMediaMode`). No network.
final class MediaServerUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testAnAccountSignsInAndTriesAPicture() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-media-server"]
    app.launch()
    app.openSettings("mediaServer")
    let address = app.textFields["mediaServer.address"]
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    attach(app, "media-server-none")
    address.tap()
    address.typeText("pictures.example.com\n")
    XCTAssertTrue(app.buttons["mediaServer.signIn"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["mediaServer.copyKey"].waitForExistence(timeout: 5))
    attach(app, "media-server-before")
    app.buttons["mediaServer.signIn"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["mediaServer.until"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["mediaServer.signIn"].waitForNonExistence(timeout: 5))
    app.buttons["mediaServer.try"].tap()
    let weight = app.staticTexts["mediaServer.weight"]
    XCTAssertTrue(weight.waitForExistence(timeout: 10))
    XCTAssertEqual(weight.label, "312 kB instead of 3.1 MB")
    attach(app, "media-server-after")

    let disconnect = app.buttons["mediaServer.disconnect"]
    for _ in 0..<4 where !disconnect.isHittable { app.swipeUp() }
    attach(app, "media-server-after-end")
    disconnect.tap()
    app.buttons.matching(NSPredicate(format: "label == 'Disconnect' AND identifier != 'mediaServer.disconnect'"))
      .firstMatch.tap()
    XCTAssertTrue(address.waitForExistence(timeout: 5))
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
