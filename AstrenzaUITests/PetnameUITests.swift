import XCTest

/// A name of one's own for somebody (docs/spec.md, "Profile"), on the synthetic account. No network.
final class PetnameUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func launch(
    _ app: XCUIApplication = .inEnglish(), size: String? = nil, appearance: XCUIDevice.Appearance = .light
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-people"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"] }
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 20))
    return app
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

  /// Opens the profile of the person whose post is the newest, and the sheet from its menu.
  @MainActor
  private func openTheSheet(_ app: XCUIApplication, as name: String) {
    let gardener = row(of: "Mara", in: app)
    XCTAssertTrue(gardener.waitForExistence(timeout: 10))
    gardener.tap()
    openTheSheetOfThisProfile(app, as: name)
  }

  @MainActor
  private func openTheSheetOfThisProfile(_ app: XCUIApplication, as name: String) {
    XCTAssertTrue(app.buttons["profile.menu"].waitForExistence(timeout: 10))
    app.buttons["profile.menu"].tap()
    app.reachInMenu("profile.name")
    attach(app, "\(name)-menu")
    app.buttons["profile.name"].tap()
    XCTAssertTrue(app.textFields["petname.field"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the field takes no typing by itself")
  }

  /// Once more when it did nothing: the sheet moves as the keyboard goes, which the typing of a test takes away.
  @MainActor
  private func tapInTheSheet(_ button: String, _ app: XCUIApplication) {
    let field = app.textFields["petname.field"]
    app.buttons[button].tap()
    if !field.waitForNonExistence(timeout: 3) { app.buttons[button].tap() }
    XCTAssertTrue(field.waitForNonExistence(timeout: 5), "the sheet stays")
  }

  /// It shows on the profile over the public one, in the rows and in the search, and a mention holds the public name.
  /// Removed, the public name is back.
  @MainActor
  func testANameOfOnesOwnShowsEverywhereAndIsNeverWritten() {
    let app = launch()
    openTheSheet(app, as: "petname")
    attach(app, "petname-empty")
    XCTAssertFalse(app.buttons["petname.save"].isEnabled)
    app.typeText("Aunt Ida")
    attach(app, "petname-typed")
    tapInTheSheet("petname.save", app)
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
    attach(app, "petname-mention")
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))

    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(row(of: "Aunt Ida", in: app).waitForExistence(timeout: 5))
    attach(app, "petname-home")

    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    app.typeText("ida")
    let person = app.descendants(matching: .any).matching(identifier: "search.person").firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 10))
    attach(app, "petname-search")
    person.tap()
    openTheSheetOfThisProfile(app, as: "petname-change")
    attach(app, "petname-change")
    tapInTheSheet("petname.remove", app)
    XCTAssertTrue(publicName.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Mara of the Garden"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "petname-removed")
  }

  /// A name another app wrote into the follow list stands in the field and nowhere else until it is saved.
  @MainActor
  func testTheNameInTheFollowListIsOffered() {
    let app = launch()
    let gardener = row(of: "Mara", in: app)
    XCTAssertTrue(gardener.waitForExistence(timeout: 10))
    gardener.tap()
    let neighbour = app.links["@Example Author 5"].firstMatch
    XCTAssertTrue(neighbour.waitForExistence(timeout: 10))
    neighbour.tap()
    XCTAssertTrue(app.staticTexts["Example Author 5"].firstMatch.waitForExistence(timeout: 10))
    openTheSheetOfThisProfile(app, as: "petname-offered")
    let offered = NSPredicate(format: "identifier == 'petname.field' AND value == 'Old neighbour'")
    XCTAssertTrue(app.textFields.matching(offered).firstMatch.waitForExistence(timeout: 5))
    attach(app, "petname-offered")
    tapInTheSheet("petname.save", app)
    XCTAssertTrue(app.descendants(matching: .any)["profile.publicName"].waitForExistence(timeout: 5))
    // The biography that names them names them so from now on.
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.links["@Old neighbour"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "petname-in-a-text")
  }

  @MainActor
  func testANameOfOnesOwnInTheDarkAtALargeTextSizeAndInJapanese() {
    for look in ["large", "ja"] {
      let app = look == "ja" ? launch(.inJapanese()) : launch(size: "AccessibilityL", appearance: .dark)
      openTheSheet(app, as: "petname-\(look)")
      app.typeText(look == "ja" ? "庭のおばさん" : "Aunt Ida by the harbour")
      attach(app, "petname-\(look)")
      tapInTheSheet("petname.save", app)
      XCTAssertTrue(app.descendants(matching: .any)["profile.publicName"].waitForExistence(timeout: 5))
      attach(app, "petname-profile-\(look)")
      openTheSheetOfThisProfile(app, as: "petname-change-\(look)")
      attach(app, "petname-change-\(look)")
      app.terminate()
    }
  }
}
