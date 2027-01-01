import XCTest

/// Who is read from no relay, from the relay diagnostics in Home and in the settings (docs/spec.md, "Relays and data").
/// No network.
final class UnroutedPeopleUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func launch(_ app: XCUIApplication = .inEnglish(), size: String? = nil) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"] }
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 20))
    return app
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Opens the people of the first reason, and leaves a picture of both pages.
  @MainActor
  private func openPeople(_ app: XCUIApplication, _ name: String) -> XCUIElement {
    XCTAssertTrue(app.descendants(matching: .any)["diagnostics.filled"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "unrouted-\(name)-filled")
    // Below the reasons: the relay that wants fewer connections, and until when.
    let refusing = app.staticTexts["wss://small.example.net"].firstMatch
    for _ in 0..<8 where !refusing.exists || refusing.frame.midY > app.frame.height * 0.8 {
      app.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(refusing.waitForExistence(timeout: 5))
    attach(app, "unrouted-\(name)-reasons")
    let reason = app.buttons["diagnostics.unrouted"].firstMatch
    // Not half behind the bar, which would take the tap.
    let bar = app.navigationBars.firstMatch.frame.maxY
    for _ in 0..<4 where !reason.exists || !reason.isHittable || reason.frame.minY < bar {
      app.swipeDown(velocity: .slow)
    }
    reason.tap()
    let person = app.buttons["unrouted.person"].firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 10))
    sleep(1)
    attach(app, "unrouted-\(name)")
    return person
  }

  @MainActor
  func testWhoIsReadFromNoRelayOpensTheirProfile() {
    let app = launch()
    app.buttons["home.diagnostics"].tap()
    let person = openPeople(app, "home")
    XCTAssertEqual(app.buttons.matching(identifier: "unrouted.person").count, 5)
    XCTAssertTrue(person.label.contains("garden-3.example.org"), person.label)
    person.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
    attach(app, "unrouted-profile")
    // Back leads through both pages to Home.
    let back = app.navigationBars.buttons.firstMatch
    back.tap()
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    back.tap()
    XCTAssertTrue(app.buttons["diagnostics.unrouted"].firstMatch.waitForExistence(timeout: 5))
    back.tap()
    XCTAssertTrue(app.buttons["home.diagnostics"].waitForExistence(timeout: 5))
    // From the settings, which close for the profile.
    app.openSettings("diagnostics")
    openPeople(app, "settings").tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["unrouted.person"].waitForNonExistence(timeout: 5))
    attach(app, "unrouted-profile-from-settings")
  }

  @MainActor
  func testInTheDarkInJapaneseAndWithLargeText() {
    XCUIDevice.shared.appearance = .dark
    let dark = launch()
    dark.buttons["home.diagnostics"].tap()
    _ = openPeople(dark, "dark")
    XCUIDevice.shared.appearance = .light
    let japanese = launch(.inJapanese())
    japanese.buttons["home.diagnostics"].tap()
    _ = openPeople(japanese, "japanese")
    let large = launch(.inJapanese(), size: "AccessibilityL")
    large.buttons["home.diagnostics"].tap()
    _ = openPeople(large, "large")
  }
}
