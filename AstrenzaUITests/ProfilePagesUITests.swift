import XCTest

/// What a profile tells and leads to (docs/spec.md, "Profile"), on the synthetic account. No network.
final class ProfilePagesUITests: XCTestCase {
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
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor
  private func openTheGardener(_ app: XCUIApplication) {
    let name = app.buttons.matching(identifier: "row.name").matching(NSPredicate(format: "label CONTAINS 'Mara'"))
      .firstMatch
    XCTAssertTrue(name.waitForExistence(timeout: 10))
    name.tap()
    XCTAssertTrue(app.buttons["profile.following"].waitForExistence(timeout: 10))
    sleep(1)
  }

  @MainActor
  func testABiographyAndItsFactsLeadOn() {
    let app = launch()
    openTheGardener(app)
    XCTAssertTrue(app.staticTexts["profile.followsYou"].exists)
    XCTAssertEqual(app.buttons["profile.website"].label, "garden.example.com")
    XCTAssertTrue(app.buttons["profile.lightning"].exists)
    attach(app, "people-profile")
    app.buttons["profile.menu"].tap()
    XCTAssertTrue(app.buttons["Copy npub"].waitForExistence(timeout: 5))
    attach(app, "people-profile-menu")
    app.closeMenu(with: "Copy npub")

    let back = app.navigationBars.buttons.firstMatch
    app.links["@Example Author 5"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Example Author 5"].firstMatch.waitForExistence(timeout: 10))
    back.tap()
    XCTAssertTrue(app.buttons["profile.website"].waitForExistence(timeout: 5))
    app.links.matching(NSPredicate(format: "label BEGINSWITH 'note1'")).firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Post"].waitForExistence(timeout: 10))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["profile.website"].waitForExistence(timeout: 5))
    app.buttons["profile.website"].tap()
    app.closePage()
    app.buttons["profile.lightning"].tap()
    XCTAssertTrue(app.buttons["zap.close"].waitForExistence(timeout: 5))
  }

  @MainActor
  func testThePeopleSomebodyFollowsAreAListWithFollowOnEach() {
    let app = launch()
    openTheGardener(app)
    app.buttons["profile.following"].tap()
    let person = app.buttons["followed.person"].firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 10))
    sleep(1)
    attach(app, "people-followed")
    // The newest is the account itself, which nobody follows from here.
    let follow = app.buttons["profile.follow"].firstMatch
    XCTAssertEqual(follow.label, "Follow")
    follow.tap()
    XCTAssertTrue(follow.wait(for: \.label, toEqual: "Following", timeout: 5))
    attach(app, "people-followed-one")
    app.buttons.matching(identifier: "followed.person").element(boundBy: 1).tap()
    XCTAssertTrue(app.buttons["profile.menu"].waitForExistence(timeout: 10))
  }

  @MainActor
  func testAProfileInTheDarkAtALargeTextSize() {
    let app = launch(size: "AccessibilityL", appearance: .dark)
    openTheGardener(app)
    attach(app, "people-profile-dark-large")
    let following = app.buttons["profile.following"]
    for _ in 0..<4 where !following.isHittable { app.swipeUp(velocity: .slow) }
    attach(app, "people-profile-dark-large-below")
    following.tap()
    XCTAssertTrue(app.buttons["followed.person"].firstMatch.waitForExistence(timeout: 10))
    attach(app, "people-followed-dark-large")
  }

  @MainActor
  func testAProfileInJapanese() {
    let app = launch(.inJapanese())
    openTheGardener(app)
    attach(app, "people-profile-ja")
    app.buttons["profile.menu"].tap()
    XCTAssertTrue(app.buttons["npubをコピー"].waitForExistence(timeout: 5))
    attach(app, "people-profile-menu-ja")
  }
}
