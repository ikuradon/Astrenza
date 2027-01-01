import XCTest

/// A name of one's own for somebody (docs/spec.md, "Profile"), on the synthetic account. No network.
final class PetnameUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    sleep(1)
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor
  private func row(of name: String, in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(identifier: "row.name").matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
  }

  /// It shows on the profile over the public one and in the rows, and a mention holds the public name.
  @MainActor
  func testANameOfOnesOwnShowsEverywhereAndIsNeverWritten() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-people"]
    app.launch()
    let gardener = row(of: "Mara", in: app)
    XCTAssertTrue(gardener.waitForExistence(timeout: 20))
    gardener.tap()
    XCTAssertTrue(app.buttons["profile.menu"].waitForExistence(timeout: 10))
    app.buttons["profile.menu"].tap()
    app.reachInMenu("profile.name")
    app.buttons["profile.name"].tap()
    let field = app.textFields["petname.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the field takes no typing by itself")
    let save = app.buttons["petname.save"]
    XCTAssertFalse(save.isEnabled)
    app.typeText("Aunt Ida")
    attach(app, "petname-typed")
    save.tap()
    // Once more when it did nothing: the sheet moves as the keyboard goes, which the typing of a test takes away.
    if !field.waitForNonExistence(timeout: 3) { save.tap() }
    XCTAssertTrue(field.waitForNonExistence(timeout: 5), "the sheet stays")
    let publicName = app.descendants(matching: .any)["profile.publicName"]
    XCTAssertTrue(publicName.waitForExistence(timeout: 5))
    XCTAssertTrue(publicName.label.contains("Mara of the Garden"), publicName.label)
    XCTAssertTrue(app.staticTexts["Aunt Ida"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "petname-profile")

    app.buttons["profile.menu"].tap()
    app.buttons["profile.mention"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 10))
    XCTAssertEqual(text.value as? String, "@Mara of the Garden ")
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))

    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(row(of: "Aunt Ida", in: app).waitForExistence(timeout: 5))
    attach(app, "petname-home")
  }
}
