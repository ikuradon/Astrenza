import XCTest

/// A profile whose newest version comes late (docs/spec.md, "Profile"): what changed fades in where it stands, and once a
/// finger has moved the list the header keeps its height, whatever the new bio needs. On the synthetic account that
/// follows somebody with an older profile stored and somebody with none, and whose relay answers after six seconds. No
/// network.
final class NewerProfileUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testANewerProfileMovesNothingUnderWhoReads() {
    let app = launch()
    open(app, "Example Old Name")
    let header = app.descendants(matching: .any)["profile.header"]
    let tabs = app.descendants(matching: .any)["profile.tab.posts"]
    let middle = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.7))
    middle.press(
      forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -40)), withVelocity: .slow,
      thenHoldForDuration: 0.3)
    let place = tabs.frame
    XCTAssertFalse(app.staticTexts["Example New Name"].exists, "it came before the list was moved")
    attach(app, "newer-profile-before")
    XCTAssertTrue(app.staticTexts["Example New Name"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["56 following"].waitForExistence(timeout: 5))
    XCTAssertEqual(tabs.frame, place, "the header changed its height")
    sleep(1)
    attach(app, "newer-profile-after")

    // Of the next one nothing is stored: grey until it comes.
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(header.waitForNonExistence(timeout: 5))
    open(app, nil)
    XCTAssertTrue(header.descendants(matching: .any)["Loading"].waitForExistence(timeout: 5))
    attach(app, "no-profile-before")
    XCTAssertTrue(app.staticTexts["Example Stranger"].waitForExistence(timeout: 10))
    attach(app, "no-profile-after")
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-newer-profiles"]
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
