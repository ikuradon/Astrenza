import XCTest

/// A profile whose newest version comes late (docs/spec.md, "Profile"): what changed fades in where it stands. On the
/// synthetic account that follows somebody with an older profile stored and somebody with none, and whose relay answers
/// after four seconds. No network.
final class NewerProfileUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testANewerProfileMovesNothing() {
    let app = launch()
    open(app, "Example Old Name")
    let tabs = app.descendants(matching: .any)["profile.tab.posts"]
    let place = tabs.frame
    attach(app, "newer-profile-before")
    XCTAssertTrue(app.staticTexts["Example New Name"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["56 following"].waitForExistence(timeout: 5))
    XCTAssertEqual(tabs.frame, place, "the header changed its height")
    sleep(1)
    attach(app, "newer-profile-after")
  }

  @MainActor
  func testAProfileNotStoredIsGreyUntilItComes() {
    let app = launch()
    open(app, nil)
    let tabs = app.descendants(matching: .any)["profile.tab.posts"]
    let place = tabs.frame
    XCTAssertTrue(
      app.descendants(matching: .any)["profile.header"].descendants(matching: .any)["Loading"].waitForExistence(
        timeout: 5))
    attach(app, "no-profile-before")
    XCTAssertTrue(app.staticTexts["Example Stranger"].waitForExistence(timeout: 10))
    XCTAssertEqual(tabs.frame, place, "the header changed its height")
    sleep(1)
    attach(app, "no-profile-after")
  }

  @MainActor
  func testTheGreyBoxesDarkAndLarge() {
    for (name, size) in [("dark", nil), ("dark-large", "UICTContentSizeCategoryAccessibilityXL")] {
      let app = launch(size: size, appearance: .dark)
      open(app, nil)
      attach(app, "no-profile-\(name)")
      app.terminate()
    }
  }

  @MainActor
  private func launch(size: String? = nil, appearance: XCUIDevice.Appearance = .light) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", "account-newer-profiles"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(app.buttons["row.name"].firstMatch.waitForExistence(timeout: 10))
    return app
  }

  /// `nil`: the person of the newest post, who has no name.
  @MainActor
  private func open(_ app: XCUIApplication, _ person: String?) {
    let names = app.buttons.matching(identifier: "row.name")
    let name =
      person.map { names.matching(NSPredicate(format: "label CONTAINS %@", $0)).firstMatch } ?? names.firstMatch
    name.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
