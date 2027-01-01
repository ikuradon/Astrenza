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
    app.buttons["timelines.edit"].tap()
    let name = app.textFields["timelines.name"]
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    name.tap()
    name.typeText("Cats\n")
    attach(app, "timelines-editor-large-dark")
    app.buttons["timelines.done"].tap()
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "Cats")
    title.tap()
    app.buttons["timelines.edit"].tap()
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    app.images["minus.circle.fill"].firstMatch.tap()
    app.buttons["Delete"].firstMatch.tap()
    XCTAssertTrue(name.waitForNonExistence(timeout: 5))
    app.buttons["timelines.done"].tap()
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "Home")
  }

  /// Each is added from its own list and shown at once, with posts Home does not have; the app opens again where the
  /// hashtag was left.
  @MainActor
  func testAHashtagAndSomebodysHomeTakeHomesPlace() {
    var app = launch("fresh")
    var title = app.buttons["home.timeline"]
    XCTAssertTrue(post(in: app, "Synthetic note 39").waitForExistence(timeout: 10))
    search("author 5", in: app)
    app.descendants(matching: .any)["search.person"].firstMatch.tap()
    add("profile", in: app)
    XCTAssertTrue(post(in: app, "Someone else's note 19").waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "Example Author 5’s Home")
    attach(app, "timelines-person")
    title.tap()
    app.collectionViews.buttons["Home"].firstMatch.tap()
    XCTAssertTrue(post(in: app, "Someone else's note").waitForNonExistence(timeout: 5))
    XCTAssertTrue(post(in: app, "Synthetic note 39").waitForExistence(timeout: 5))

    app.tabBars.buttons["Search"].tap()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    search("#synthetic\n", in: app)
    add("hashtag", in: app)
    XCTAssertTrue(post(in: app, "Tagged note 19").waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "#synthetic")
    XCTAssertTrue(post(in: app, "Synthetic note").waitForNonExistence(timeout: 5))
    attach(app, "timelines-hashtag")
    // The settings' own way to the diagnostics names it too.
    app.openSettings("diagnostics")
    let named = app.staticTexts["diagnostics.timeline"]
    for _ in 0..<6 where !named.exists { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(named.waitForExistence(timeout: 5))
    attach(app, "timelines-diagnostics")
    app.closeSettings()
    app.swipeUp(velocity: .slow)
    let read = text(in: app, "Tagged note 14 ")
    XCTAssertTrue(read.isHittable)
    let place = read.frame.minY
    app.tabBars.buttons["Messages"].tap()
    app.terminate()

    app = launch("kept")
    title = app.buttons["home.timeline"]
    XCTAssertTrue(text(in: app, "Tagged note 14 ").waitForExistence(timeout: 10))
    XCTAssertEqual(text(in: app, "Tagged note 14 ").frame.minY, place, accuracy: 1)
    XCTAssertEqual(title.value as? String, "#synthetic")
    app.terminate()
    showItAllLargeAndDark()
  }

  @MainActor
  private func showItAllLargeAndDark() {
    let app = launch("kept", size: "UICTContentSizeCategoryAccessibilityXL", appearance: .dark)
    let title = app.buttons["home.timeline"]
    XCTAssertTrue(post(in: app, "Tagged note").waitForExistence(timeout: 10))
    attach(app, "timelines-hashtag-large-dark")
    title.tap()
    attach(app, "timelines-both-menu-large-dark")
    app.buttons["timelines.edit"].tap()
    XCTAssertTrue(app.textFields["timelines.name"].waitForExistence(timeout: 5))
    attach(app, "timelines-both-editor-large-dark")
    let add = app.buttons["timelines.add"]
    for _ in 0..<6 where !add.isHittable { app.swipeUp(velocity: .slow) }
    add.tap()
    choose("Someone’s Home", from: "timelines.origin", in: app)
    let field = app.textFields["timelines.person"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.typeText("nobody")
    app.buttons["timelines.save"].tap()
    XCTAssertTrue(app.staticTexts["timelines.problem"].waitForExistence(timeout: 5))
    attach(app, "timelines-person-large-dark")
  }

  @MainActor
  private func search(_ text: String, in app: XCUIApplication) {
    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    if app.buttons["search.clear"].exists { app.buttons["search.clear"].tap() }
    field.tap()
    field.typeText(text)
  }

  /// "Add to timelines" in the menu of the `list` on screen, then "Show it".
  @MainActor
  private func add(_ list: String, in app: XCUIApplication) {
    let menu = app.buttons["\(list).menu"]
    XCTAssertTrue(menu.waitForExistence(timeout: 5))
    menu.tap()
    let add = app.buttons["\(list).addTimeline"]
    XCTAssertTrue(add.waitForExistence(timeout: 5))
    attach(app, "timelines-\(list)-menu")
    add.tap()
    let show = app.alerts.buttons["Show it"]
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    attach(app, "timelines-\(list)-added")
    show.tap()
  }

  @MainActor
  private func addMedia(_ app: XCUIApplication, _ title: XCUIElement) {
    openForm(app, title)
    XCTAssertFalse(app.buttons["timelines.save"].isEnabled, "without a condition it would be Home")
    choose("Media", from: "timelines.shows", in: app)
    app.buttons["timelines.save"].tap()
    XCTAssertTrue(app.textFields["timelines.name"].waitForExistence(timeout: 5))
  }

  /// The form of a new timeline.
  @MainActor
  func openForm(_ app: XCUIApplication, _ title: XCUIElement) {
    title.tap()
    tap("timelines.edit", in: app)
    tap("timelines.add", in: app)
    XCTAssertTrue(app.buttons["timelines.save"].waitForExistence(timeout: 5))
  }

  @MainActor
  func tap(_ button: String, in app: XCUIApplication) {
    let button = app.buttons[button].firstMatch
    XCTAssertTrue(button.waitForExistence(timeout: 5))
    button.tap()
  }

  /// One of the choices in the menu of a row.
  @MainActor
  func choose(_ choice: String, from row: String, in app: XCUIApplication) {
    tap(row, in: app)
    tap(choice, in: app)
  }

  @MainActor
  func launch(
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
  func post(in app: XCUIApplication, _ text: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  private func text(in app: XCUIApplication, _ start: String) -> XCUIElement {
    app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
  }

  @MainActor
  func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
