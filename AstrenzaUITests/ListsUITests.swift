import XCTest

/// Lists of people and the timeline of one (docs/spec.md, "Lists") on the synthetic account. No network.
final class ListsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// Somebody goes on a list and on a new one from their profile's menu; the list shows them, and its timeline opens in
  /// Home's place. Deleting the list asks first, and takes the timeline along.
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
    takeOffAndPutBack(author, in: app)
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
    delete(walkers, in: app)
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

  // MARK: Steps

  /// By a swipe, which "Undo" takes back, and then by the minus sign that "Edit" shows.
  @MainActor
  private func takeOffAndPutBack(_ person: XCUIElement, in app: XCUIApplication) {
    person.swipeLeft()
    tap("Delete", in: app)
    XCTAssertTrue(person.waitForNonExistence(timeout: 5))
    attach(app, "lists-undo")
    tap("undo", in: app)
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    tap("list.edit", in: app)
    attach(app, "lists-edit")
    let signs = app.images.matching(identifier: "minus.circle.fill")
    signs.element(boundBy: signs.count - 1).tap()
    tap("Delete", in: app)
    XCTAssertTrue(person.waitForNonExistence(timeout: 5))
  }

  /// The list whose timeline Home shows.
  @MainActor
  private func delete(_ list: XCUIElement, in app: XCUIApplication) {
    openLists(app)
    list.tap()
    let delete = app.buttons["list.delete"]
    for _ in 0..<8 where !(delete.exists && delete.isHittable) { app.swipeUp(velocity: .slow) }
    delete.tap()
    let confirm = app.buttons.matching(NSPredicate(format: "label == 'Delete list' AND identifier != 'list.delete'"))
      .firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    attach(app, "lists-delete")
    confirm.tap()
    XCTAssertTrue(app.navigationBars["Your lists"].waitForExistence(timeout: 5))
    XCTAssertTrue(list.waitForNonExistence(timeout: 5))
    back(app)
    XCTAssertTrue(app.buttons["timelines.add"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.textFields["timelines.name"].waitForNonExistence(timeout: 5))
    app.buttons["timelines.done"].tap()
    XCTAssertTrue(app.buttons["timelines.done"].waitForNonExistence(timeout: 5))
    XCTAssertEqual(app.buttons["home.timeline"].value as? String, "Home")
  }

  @MainActor
  private func launch(_ fixture: String) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture, "-AstrenzaFixturePositions", "fresh"]
    app.launch()
    return app
  }

  @MainActor
  private func openLists(_ app: XCUIApplication) {
    XCTAssertTrue(app.buttons["home.timeline"].waitForExistence(timeout: 10))
    app.editTimelines()
    XCTAssertTrue(app.buttons["timelines.done"].waitForExistence(timeout: 5))
    let lists = app.buttons["timelines.lists"]
    for _ in 0..<8 where !(lists.exists && lists.isHittable) { app.swipeUp(velocity: .slow) }
    lists.tap()
    XCTAssertTrue(list("Walkers", in: app).waitForExistence(timeout: 5))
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
