import XCTest

/// A search kept as a timeline (docs/spec.md, "Timelines") on the synthetic account: of its relays the first searches,
/// the second lists what fits best, the third sends nothing new. No network.
final class SearchTimelineUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// Search, "Keep as a timeline", and the timeline lists what the relay found. With a relay that cannot be paged it
  /// says so.
  @MainActor
  func testASearchIsKeptAsATimeline() {
    let app = launch(.inEnglish(), "fresh")
    findOnRelays(app)
    attach(app, "search-timeline-keep")
    app.buttons["search.keep"].tap()
    XCTAssertTrue(app.buttons["timelines.cancel"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textFields["timelines.filter.search"].value as? String, "walk")
    XCTAssertTrue(app.staticTexts["wss://relay.example.com"].exists, "the relay the search went to")
    attach(app, "search-timeline-form")
    app.buttons["timelines.save"].tap()
    let show = app.alerts.buttons["Show it"]
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    attach(app, "search-timeline-added")
    show.tap()
    XCTAssertTrue(post("found on a relay", in: app).waitForExistence(timeout: 10))
    XCTAssertFalse(post("Synthetic note", in: app).exists)
    XCTAssertEqual(app.buttons["home.timeline"].value as? String, "walk · relay.example.com")
    attach(app, "search-timeline")

    app.tabBars.buttons["Search"].tap()
    let keep = app.buttons["search.keep"]
    XCTAssertTrue(keep.waitForExistence(timeout: 5))
    XCTAssertFalse(keep.isEnabled, "it is a timeline already")
    app.tabBars.buttons["Home"].tap()

    addRelays(app)
    let notice = app.descendants(matching: .any)["home.searchNotice"].firstMatch
    XCTAssertTrue(notice.waitForExistence(timeout: 5))
    XCTAssertTrue(notice.label.contains("relay.example.org lists what fits best"), notice.label)
    attach(app, "search-timeline-reasons")
    app.buttons["home.searchNotice.close"].tap()
    XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
    app.terminate()
    showItLargeAndDark()
  }

  @MainActor
  private func showItLargeAndDark() {
    let app = launch(.inEnglish(), "kept", size: "UICTContentSizeCategoryAccessibilityXL", appearance: .dark)
    let notice = app.descendants(matching: .any)["home.searchNotice"].firstMatch
    XCTAssertTrue(notice.waitForExistence(timeout: 10))
    XCTAssertTrue(post("walk", in: app).exists)
    attach(app, "search-timeline-reasons-large-dark")
    app.buttons["home.searchNotice.close"].tap()
    XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
    attach(app, "search-timeline-large-dark")
    fillForm(app)
    let destination = app.descendants(matching: .any)["timelines.filter.destination"].firstMatch
    XCTAssertTrue(destination.label.contains("relay.example.com"), destination.label)
    attach(app, "search-timeline-destination-large-dark")
  }
}

extension JapaneseUITests {
  /// The same way in Japanese.
  @MainActor
  func testASearchKeptAsATimelineSpeaksJapanese() throws {
    for look in [
      Look(name: "default"), Look(name: "large", appearance: .dark, size: "UICTContentSizeCategoryAccessibilityL"),
    ] {
      let app = launch(.inJapanese(), "fresh", size: look.size, appearance: look.appearance)
      findOnRelays(app)
      try check(app, at: "search-timeline-keep", look)
      app.buttons["search.keep"].tap()
      XCTAssertTrue(app.buttons["timelines.cancel"].waitForExistence(timeout: 5))
      try check(app, at: "search-timeline-form", look)
      app.buttons["timelines.save"].tap()
      let show = app.alerts.buttons["表示"]
      XCTAssertTrue(show.waitForExistence(timeout: 5))
      show.tap()
      XCTAssertTrue(app.buttons["home.timeline"].waitForExistence(timeout: 5))
      addRelays(app)
      let notice = app.descendants(matching: .any)["home.searchNotice"].firstMatch
      XCTAssertTrue(notice.waitForExistence(timeout: 5))
      try check(app, at: "search-timeline-reasons", look)
      app.buttons["home.searchNotice.close"].tap()
      fillForm(app)
      try check(app, at: "search-timeline-destination", look)
      app.terminate()
    }
  }
}

// The steps of both.
extension XCTestCase {
  @MainActor
  fileprivate func launch(
    _ app: XCUIApplication, _ positions: String, size: String? = nil, appearance: XCUIDevice.Appearance = .light
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", "account", "-AstrenzaFixturePositions", positions]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(app.buttons["home.timeline"].waitForExistence(timeout: 10))
    return app
  }

  /// Searches on relays, down to the button that keeps the search.
  @MainActor
  fileprivate func findOnRelays(_ app: XCUIApplication) {
    app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["Search", "検索"])).firstMatch.tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("walk")
    // The key, as a typed return leaves the Kana keyboard standing; a keyboard below the screen has none.
    let key = app.keyboards.buttons["Search"]
    if key.waitForExistence(timeout: 5), key.isHittable { key.tap() } else { field.typeText("\n") }
    reach(app.buttons["search.keep"], in: app)
  }

  /// A relay that lists what fits best and one that sends nothing new go into the timeline on screen.
  @MainActor
  fileprivate func addRelays(_ app: XCUIApplication) {
    app.buttons["home.timeline"].tap()
    tap(app.buttons["timelines.edit"], in: app)
    tap(app.buttons["timelines.change"], in: app)
    let relay = app.textFields["timelines.filter.relay"]
    for address in ["wss://relay.example.org", "wss://relay.example.net"] {
      reach(relay, in: app)
      relay.tap()
      relay.typeText("\(address)\n")
      XCTAssertTrue(app.staticTexts[address].waitForExistence(timeout: 5))
    }
    app.buttons["timelines.save"].tap()
    tap(app.buttons["timelines.done"], in: app)
  }

  /// The form of a new timeline from relays, with words to search for and no relay.
  @MainActor
  fileprivate func fillForm(_ app: XCUIApplication) {
    app.buttons["home.timeline"].tap()
    tap(app.buttons["timelines.edit"], in: app)
    tap(app.buttons["timelines.add"], in: app)
    tap(app.buttons["timelines.origin"], in: app)
    let filter = app.buttons.matching(NSPredicate(format: "label IN %@", ["Relays or a filter", "リレーとフィルタ"]))
    tap(filter.firstMatch, in: app)
    let words = app.textFields["timelines.filter.search"]
    reach(words, in: app)
    words.tap()
    words.typeText("walk")
    reach(app.descendants(matching: .any)["timelines.filter.destination"].firstMatch, in: app)
  }

  @MainActor
  private func tap(_ button: XCUIElement, in app: XCUIApplication) {
    reach(button, in: app)
    button.tap()
  }

  @MainActor
  private func reach(_ element: XCUIElement, in app: XCUIApplication) {
    _ = element.waitForExistence(timeout: 5)
    // By small steps over a keyboard: a swipe takes what is hidden behind one past the screen's top.
    let (from, to) = (CGVector(dx: 0.02, dy: 0.5), CGVector(dx: 0.02, dy: 0.3))
    for _ in 0..<30 where !(element.exists && element.isHittable) {
      app.coordinate(withNormalizedOffset: from).press(
        forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: to), withVelocity: .default,
        thenHoldForDuration: 0.1)
    }
    XCTAssertTrue(element.isHittable, "\(element)")
  }

  @MainActor
  fileprivate func post(_ text: String, in app: XCUIApplication) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  fileprivate func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
