import XCTest

/// Lists of people, and the form of a timeline from a list or from an own filter.
extension JapaneseUITests {
  @MainActor
  func testListsAndFiltersSpeakJapanese() throws {
    for look in [
      Look(name: "default"), Look(name: "large", appearance: .dark, size: "UICTContentSizeCategoryAccessibilityL"),
    ] {
      let app = launch("account-writer", look)
      try adding(app, look)
      app.buttons["home.timeline"].tap()
      app.buttons["timelines.edit"].tap()
      XCTAssertTrue(app.buttons["timelines.add"].waitForExistence(timeout: 5))
      try lists(app, look)
      try form(app, look)
      app.terminate()
    }
  }

  /// The author of Home's first post, from the menu of their profile.
  @MainActor
  private func adding(_ app: XCUIApplication, _ look: Look) throws {
    let name = app.buttons["row.name"].firstMatch
    XCTAssertTrue(name.waitForExistence(timeout: 10))
    name.tap()
    XCTAssertTrue(app.buttons["profile.menu"].waitForExistence(timeout: 5))
    app.buttons["profile.menu"].tap()
    XCTAssertTrue(app.buttons["profile.addToList"].waitForExistence(timeout: 5))
    app.buttons["profile.addToList"].tap()
    XCTAssertTrue(app.buttons["lists.list"].firstMatch.waitForExistence(timeout: 5))
    try check(app, at: "lists-add", look)
    app.buttons["lists.done"].tap()
    XCTAssertTrue(app.buttons["lists.done"].waitForNonExistence(timeout: 5))
    back(app)
  }

  @MainActor
  private func lists(_ app: XCUIApplication, _ look: Look) throws {
    show(app.buttons["timelines.lists"], in: app)
    app.buttons["timelines.lists"].tap()
    let list = app.buttons.matching(NSPredicate(format: "identifier == 'lists.list' AND label CONTAINS 'Walkers'"))
    XCTAssertTrue(list.firstMatch.waitForExistence(timeout: 5))
    try check(app, at: "lists", look)
    list.firstMatch.tap()
    XCTAssertTrue(app.buttons["list.addTimeline"].waitForExistence(timeout: 5))
    try check(app, at: "lists-one", look)
    show(app.buttons["list.delete"], in: app)
    try check(app, at: "lists-one-below", look)
    back(app)
    back(app)
  }

  @MainActor
  private func form(_ app: XCUIApplication, _ look: Look) throws {
    show(app.buttons["timelines.add"], in: app)
    app.buttons["timelines.add"].tap()
    app.buttons["timelines.origin"].tap()
    app.buttons["リストのユーザ"].tap()
    XCTAssertTrue(app.buttons["timelines.list.own"].firstMatch.waitForExistence(timeout: 5))
    try check(app, at: "lists-form", look)
    app.buttons["timelines.origin"].tap()
    app.buttons["リレーとフィルタ"].tap()
    let relay = app.textFields["timelines.filter.relay"]
    XCTAssertTrue(relay.waitForExistence(timeout: 5))
    try check(app, at: "filter-form", look)
    let asText = app.switches["timelines.filter.asText"]
    show(asText, in: app)
    asText.switches.firstMatch.tap()
    show(app.descendants(matching: .any)["timelines.filter.text"].firstMatch, in: app)
    try check(app, at: "filter-text", look)
    asText.switches.firstMatch.tap()
    show(app.switches["timelines.filter.reposts"], in: app)
    try check(app, at: "filter-form-below", look)
  }

  @MainActor
  private func show(_ element: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<10 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(element.isHittable)
  }
}
