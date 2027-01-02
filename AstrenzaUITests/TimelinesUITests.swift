import XCTest

/// The user's own timelines (docs/spec.md, "Timelines") on the synthetic account, whose Home has one post with a
/// picture. No network.
final class TimelinesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testATimelineOfPicturesTakesHomesPlaceAndHomeIsWhereItWas() {
    let app = launch("fresh")
    let title = app.buttons["home.timeline"]
    XCTAssertTrue(title.waitForExistence(timeout: 10))
    XCTAssertEqual(title.value as? String, "Home")
    XCTAssertTrue(post(in: app, "Synthetic note 39").waitForExistence(timeout: 5))
    app.swipeUp(velocity: .slow)
    let read = text(in: app, "Synthetic note 37:")
    XCTAssertTrue(read.isHittable)
    let place = read.frame.minY

    addMedia(app, title)
    attach(app, "timelines-editor")
    app.buttons["timelines.done"].tap()
    title.tap()
    let media = app.buttons["Media"]
    XCTAssertTrue(media.waitForExistence(timeout: 5))
    attach(app, "timelines-menu")
    media.tap()
    XCTAssertTrue(post(in: app, "Synthetic picture").waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "Media")
    XCTAssertTrue(post(in: app, "Synthetic note").waitForNonExistence(timeout: 5))
    attach(app, "timelines-media")
    // The older posts have no picture: the list says so instead of loading on and on.
    let end = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "No posts found back to")).firstMatch
    XCTAssertTrue(end.waitForExistence(timeout: 20))
    attach(app, "timelines-end")

    title.tap()
    app.collectionViews.buttons["Home"].firstMatch.tap()
    XCTAssertTrue(read.waitForExistence(timeout: 5))
    XCTAssertEqual(read.frame.minY, place, accuracy: 1)
    XCTAssertEqual(title.value as? String, "Home")

    // The app opens on the one that was shown, and deleting that one shows Home.
    title.tap()
    media.tap()
    XCTAssertTrue(post(in: app, "Synthetic picture").waitForExistence(timeout: 5))
    app.terminate()
    openItAgainNameItAndDeleteIt()
  }

  @MainActor
  private func openItAgainNameItAndDeleteIt() {
    let app = launch("kept", size: "UICTContentSizeCategoryAccessibilityXL", appearance: .dark)
    XCTAssertTrue(post(in: app, "Synthetic picture").waitForExistence(timeout: 10))
    let title = app.buttons["home.timeline"]
    XCTAssertEqual(title.value as? String, "Media")
    attach(app, "timelines-media-large-dark")
    title.tap()
    attach(app, "timelines-menu-large-dark")
    app.reachInMenu("timelines.edit")
    app.buttons["timelines.edit"].tap()
    let name = app.textFields["timelines.name"]
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    name.tap()
    name.typeText("Cats\n")
    attach(app, "timelines-editor-large-dark")
    app.buttons["timelines.done"].tap()
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "Cats")
    app.editTimelines()
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    app.images["minus.circle.fill"].firstMatch.tap()
    app.buttons["Delete"].firstMatch.tap()
    XCTAssertTrue(name.waitForNonExistence(timeout: 5))
    app.buttons["timelines.done"].tap()
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "Home")
  }

  @MainActor
  private func addMedia(_ app: XCUIApplication, _ title: XCUIElement) {
    title.tap()
    tap("timelines.edit", in: app)
    tap("timelines.add", in: app)
    XCTAssertTrue(app.buttons["timelines.save"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["timelines.save"].isEnabled, "without a condition it would be Home")
    tap("timelines.shows", in: app)
    tap("Media", in: app)
    app.buttons["timelines.save"].tap()
    XCTAssertTrue(app.textFields["timelines.name"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func tap(_ button: String, in app: XCUIApplication) {
    let button = app.buttons[button].firstMatch
    XCTAssertTrue(button.waitForExistence(timeout: 5))
    button.tap()
  }

  @MainActor
  private func launch(
    _ positions: String, size: String? = nil, appearance: XCUIDevice.Appearance = .light
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account", "-AstrenzaFixturePositions", positions]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    return app
  }

  @MainActor
  private func post(in app: XCUIApplication, _ text: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  private func text(in app: XCUIApplication, _ start: String) -> XCUIElement {
    app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
