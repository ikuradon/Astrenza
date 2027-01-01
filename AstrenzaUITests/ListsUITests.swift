import XCTest

/// Lists of people, and timelines from a list, from relays and from an own filter (docs/spec.md, "Lists" and
/// "Timelines") on the synthetic account. No network.
final class ListsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// Somebody goes on a list and on a new one from their profile's menu; the list shows them, and its timeline opens in
  /// Home's place.
  @MainActor
  func testAPersonGoesOnAListWhoseTimelineTakesHomesPlace() {
    let app = launch("account-writer")
    XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 10))
    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("author 9")
    app.descendants(matching: .any)["search.person"].firstMatch.tap()
    tap("profile.menu", in: app)
    let add = app.buttons["profile.addToList"]
    XCTAssertTrue(add.waitForExistence(timeout: 5))
    attach(app, "lists-profile-menu")
    add.tap()
    let walkers = list("Walkers", in: app)
    XCTAssertTrue(walkers.waitForExistence(timeout: 5))
    XCTAssertTrue(list("Synthetic starter pack", in: app).isSelected)
    XCTAssertFalse(walkers.isSelected)
    walkers.tap()
    wait(for: [expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: walkers)], timeout: 5)
    let new = app.textFields["lists.new"]
    new.tap()
    new.typeText("Test friends\n")
    XCTAssertTrue(list("Test friends", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(list("Test friends", in: app).isSelected)
    attach(app, "lists-add")
    app.buttons["lists.done"].tap()

    app.tabBars.buttons["Home"].tap()
    openLists(app)
    attach(app, "lists-own")
    list("Walkers", in: app).tap()
    XCTAssertTrue(app.descendants(matching: .any)["list.person"].firstMatch.waitForExistence(timeout: 5))
    let author = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == 'list.person' AND label CONTAINS 'Author 9'")).firstMatch
    XCTAssertTrue(author.waitForExistence(timeout: 5))
    XCTAssertTrue(app.descendants(matching: .any)["list.private"].waitForExistence(timeout: 5))
    attach(app, "lists-one")
    tap("list.addTimeline", in: app)
    app.buttons["Remove Example Author 9"].tap()
    XCTAssertTrue(author.waitForNonExistence(timeout: 5))
    back(app)
    back(app)
    XCTAssertTrue(app.textFields["timelines.name"].waitForExistence(timeout: 5))
    attach(app, "lists-timelines")
    app.buttons["timelines.done"].tap()
    app.buttons["home.timeline"].tap()
    tap("Walkers", in: app)
    XCTAssertTrue(post("Someone else's note 19", in: app).waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons["home.timeline"].value as? String, "Walkers")
    attach(app, "lists-timeline")
  }

  /// The newer name comes while the list is open: the field has that one, and offers no saving of the older.
  @MainActor
  func testANewerNameFromTheRelaysIsNotOfferedToBeWrittenOver() {
    let app = launch("account-writer-renamed")
    openLists(app)
    list("Walkers", in: app).tap()
    let name = app.textFields["list.name"]
    XCTAssertTrue(app.navigationBars["Hikers"].waitForExistence(timeout: 30))
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    XCTAssertEqual(name.value as? String, "Hikers")
    XCTAssertTrue(app.buttons["list.rename"].waitForNonExistence(timeout: 5))
    attach(app, "lists-newer-name")
  }

  /// A deleted list asks first, and takes its timeline along.
  @MainActor
  func testADeletedListTakesItsTimelineAlong() {
    let app = launch("account-writer", size: "UICTContentSizeCategoryAccessibilityXL", appearance: .dark)
    openLists(app)
    attach(app, "lists-own-large-dark")
    list("Walkers", in: app).tap()
    reach(app.buttons["list.addTimeline"], in: app)
    app.buttons["list.addTimeline"].tap()
    attach(app, "lists-one-large-dark")
    let delete = app.buttons["list.delete"]
    reach(delete, in: app)
    attach(app, "lists-one-end-large-dark")
    delete.tap()
    let confirm = app.buttons.matching(NSPredicate(format: "label == 'Delete list' AND identifier != 'list.delete'"))
      .firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    attach(app, "lists-delete-large-dark")
    confirm.tap()
    XCTAssertTrue(app.navigationBars["Your lists"].waitForExistence(timeout: 5))
    XCTAssertTrue(list("Walkers", in: app).waitForNonExistence(timeout: 5))
    back(app)
    XCTAssertTrue(app.buttons["timelines.add"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.textFields["timelines.name"].waitForNonExistence(timeout: 5))
  }

  /// One from a list, chosen in the form, and one from a relay with a hashtag, first as fields and then as text.
  @MainActor
  func testAListAndAFilterAreChosenInTheForm() {
    var app = launch("account", "fresh")
    openForm(app)
    choose("A list of people", in: app)
    let own = app.buttons.matching(NSPredicate(format: "identifier == 'timelines.list.own'"))
    XCTAssertTrue(own.firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["timelines.save"].isEnabled)
    own.containing(NSPredicate(format: "label CONTAINS 'starter pack'")).firstMatch.tap()
    attach(app, "lists-form")
    app.buttons["timelines.save"].tap()

    tap("timelines.add", in: app)
    choose("Relays or a filter", in: app)
    attach(app, "filter-form-new")
    XCTAssertFalse(app.buttons["timelines.save"].isEnabled, "it would be anybody's posts on no relay in particular")
    type("https://example.com", into: "timelines.filter.relay", in: app)
    XCTAssertTrue(app.staticTexts["timelines.filter.relay.problem"].waitForExistence(timeout: 5))
    attach(app, "filter-relay-refused")
    let relay = app.textFields["timelines.filter.relay"]
    relay.tap()
    relay.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "wss://relay.example.com\n")
    XCTAssertTrue(app.staticTexts["wss://relay.example.com"].waitForExistence(timeout: 5))
    type("synthetic", into: "timelines.filter.hashtags", in: app)
    attach(app, "filter-form")
    let asText = app.switches["timelines.filter.asText"]
    uncover(asText, in: app)
    asText.switches.firstMatch.tap()
    let text = app.descendants(matching: .any)["timelines.filter.text"].firstMatch
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertEqual(text.value as? String, ##"{"kinds":[1,6],"#t":["synthetic"]}"##)
    attach(app, "filter-text")
    app.buttons["timelines.save"].tap()
    XCTAssertTrue(app.textFields["timelines.name"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "filter-timelines")
    app.buttons["timelines.done"].tap()
    app.buttons["home.timeline"].tap()
    tap("relay.example.com · #synthetic", in: app)
    XCTAssertTrue(post("Tagged note 19", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(post("Synthetic note", in: app).waitForNonExistence(timeout: 5))
    attach(app, "filter-timeline")
    app.terminate()

    app = launch("account", "kept", size: "UICTContentSizeCategoryAccessibilityXL", appearance: .dark)
    XCTAssertTrue(post("Tagged note", in: app).waitForExistence(timeout: 10))
    editTimelines(app)
    let change = app.buttons.matching(identifier: "timelines.change").element(boundBy: 1)
    reach(change, in: app)
    change.tap()
    XCTAssertTrue(app.staticTexts["wss://relay.example.com"].waitForExistence(timeout: 5))
    attach(app, "filter-form-large-dark")
    reach(app.switches["timelines.filter.reposts"], in: app)
    attach(app, "filter-form-end-large-dark")
  }

  // MARK: Steps

  @MainActor
  private func launch(
    _ fixture: String, _ positions: String = "fresh", size: String? = nil,
    appearance: XCUIDevice.Appearance = .light
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture, "-AstrenzaFixturePositions", positions]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    return app
  }

  @MainActor
  private func editTimelines(_ app: XCUIApplication) {
    XCTAssertTrue(app.buttons["home.timeline"].waitForExistence(timeout: 10))
    app.editTimelines()
    XCTAssertTrue(app.buttons["timelines.done"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func openLists(_ app: XCUIApplication) {
    editTimelines(app)
    reach(app.buttons["timelines.lists"], in: app)
    app.buttons["timelines.lists"].tap()
    XCTAssertTrue(list("Walkers", in: app).waitForExistence(timeout: 5))
  }

  @MainActor
  private func openForm(_ app: XCUIApplication) {
    editTimelines(app)
    tap("timelines.add", in: app)
  }

  /// Whose posts the new timeline shows.
  @MainActor
  private func choose(_ origin: String, in app: XCUIApplication) {
    tap("timelines.origin", in: app)
    tap(origin, in: app)
  }

  @MainActor
  private func list(_ title: String, in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "identifier == 'lists.list' AND label BEGINSWITH %@", title)).firstMatch
  }

  @MainActor
  private func tap(_ button: String, in app: XCUIApplication) {
    let button = app.buttons[button].firstMatch
    XCTAssertTrue(button.waitForExistence(timeout: 10))
    button.tap()
  }

  @MainActor
  private func type(_ text: String, into field: String, in app: XCUIApplication) {
    let field = app.textFields[field]
    reach(field, in: app)
    field.tap()
    field.typeText("\(text)\n")
  }

  @MainActor
  private func reach(_ element: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(element.isHittable)
  }

  /// Scrolls back to what the form's bar may cover: there it counts as hittable all the same.
  @MainActor
  private func uncover(_ element: XCUIElement, in app: XCUIApplication) {
    let bar = app.navigationBars["New timeline"].frame
    if !element.isHittable || element.frame.minY < bar.maxY { app.swipeDown(velocity: .slow) }
  }

  @MainActor
  private func back(_ app: XCUIApplication) { app.navigationBars.buttons.element(boundBy: 0).tap() }

  @MainActor
  private func post(_ text: String, in app: XCUIApplication) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
