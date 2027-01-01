import XCTest

/// The preview server (docs/spec.md, "Preview server") on the fixture accounts, with a made-up server in the app
/// (`FixtureMediaMode`). No network.
final class MediaServerUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testAnAccountSignsInAndTriesAPicture() {
    let app = launch("account-writer-media-server")
    openPreviewServer(app)
    attach(app, "media-server-none")
    connect(app)
    XCTAssertTrue(app.buttons["mediaServer.signIn"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["mediaServer.copyKey"].waitForExistence(timeout: 5))
    attach(app, "media-server-before")
    app.buttons["mediaServer.signIn"].tap()
    XCTAssertTrue(element(app, "mediaServer.until").waitForExistence(timeout: 10))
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
    XCTAssertTrue(app.textFields["mediaServer.address"].waitForExistence(timeout: 5))
  }

  private struct Look {
    let name: String
    var appearance = XCUIDevice.Appearance.light
    var size: String?
  }

  private static let looks = [
    Look(name: "light"), Look(name: "dark", appearance: .dark),
    Look(name: "large", size: "UICTContentSizeCategoryAccessibilityXL"),
  ]

  @MainActor
  private func launch(_ fixture: String, _ look: Look = Look(name: "light")) -> XCUIApplication {
    XCUIDevice.shared.appearance = look.appearance
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size = look.size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    return app
  }

  @MainActor
  private func openPreviewServer(_ app: XCUIApplication) {
    app.openSettings("mediaServer")
    XCTAssertTrue(app.textFields["mediaServer.address"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func connect(_ app: XCUIApplication) {
    let address = app.textFields["mediaServer.address"]
    address.tap()
    address.typeText("pictures.example.com\n")
  }

  @MainActor
  private func card(_ app: XCUIApplication, _ words: String) -> XCUIElement {
    app.buttons.matching(identifier: "row.link").matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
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
