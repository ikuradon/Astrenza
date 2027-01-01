import XCTest

/// The Search tab, a hashtag's list and the order of the tabs (docs/spec.md) on the synthetic account, one of whose
/// relays searches (`FixtureTimeline.onlyOnRelays`). No network.
final class SearchUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(_ fixture: String = "account", size: String? = nil) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(app.tabBars.buttons["Search"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func openSearch(_ app: XCUIApplication) -> XCUIElement {
    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    return field
  }

  @MainActor
  private func post(_ text: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// People and posts of this device while typing, relays on the search key; a person found opens, and so does a
  /// hashtag, each on this tab.
  @MainActor
  func testWordsFindPeopleAndPostsHereThenOnRelays() {
    let app = launch()
    let field = openSearch(app)
    XCTAssertTrue(app.descendants(matching: .any)["search.hint"].waitForExistence(timeout: 5))
    attach(app, "search-hint")
    field.tap()
    field.typeText("author 5")
    let person = app.descendants(matching: .any)["search.person"].firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    attach(app, "search-people")
    person.tap()
    XCTAssertTrue(app.staticTexts["Example Author 5"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.navigationBars["Example Author 5"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()

    app.buttons["search.clear"].tap()
    field.tap()
    field.typeText("walk")
    XCTAssertTrue(post("for the walk", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(app.descendants(matching: .any)["search.destination"].label.contains("relay.example.com"))
    XCTAssertTrue(post("found on a relay", in: app).waitForNonExistence(timeout: 5))
    attach(app, "search-here")
    field.typeText("\n")
    XCTAssertTrue(app.descendants(matching: .any)["search.answered"].waitForExistence(timeout: 5))
    // A page opened from what was found takes nothing of it away.
    app.links.matching(NSPredicate(format: "label BEGINSWITH 'news.example.com/'")).firstMatch.tap()
    app.closePage()
    Thread.sleep(forTimeInterval: 1)
    XCTAssertTrue(app.descendants(matching: .any)["search.answered"].waitForExistence(timeout: 5))
    app.swipeUp()
    XCTAssertTrue(post("found on a relay", in: app).waitForExistence(timeout: 5))
    attach(app, "search-relays")

    // The hashtag of the last post found. The first one's may be under the field, where a tap scrolls the list to it.
    let hashtags = app.links.matching(identifier: "#synthetic")
    XCTAssertTrue(hashtags.firstMatch.waitForExistence(timeout: 5))
    hashtags.element(boundBy: hashtags.count - 1).tap()
    XCTAssertTrue(app.navigationBars["#synthetic"].waitForExistence(timeout: 5))
    XCTAssertTrue(post("for the walk", in: app).waitForExistence(timeout: 5))
    attach(app, "hashtag")

    // Other words start at the top again.
    app.navigationBars.buttons.firstMatch.tap()
    let header = app.staticTexts["On this device"]
    XCTAssertTrue(post("found on a relay", in: app).waitForExistence(timeout: 5))
    XCTAssertFalse(header.exists && header.isHittable)
    field.tap()
    field.typeText(XCUIKeyboardKey.delete.rawValue)
    XCTAssertTrue(header.waitForExistence(timeout: 5))
    XCTAssertTrue(header.isHittable)
  }

  /// `#word` and the search key open the hashtag's list, an address its profile; a private key leaves the field at once.
  @MainActor
  func testAHashtagAndAnAddressOpenAndAPrivateKeyIsRefused() {
    let app = launch()
    let field = openSearch(app)
    field.tap()
    field.typeText("#Synthetic")
    XCTAssertTrue(app.descendants(matching: .any)["search.open"].waitForExistence(timeout: 5))
    attach(app, "search-hashtag")
    field.typeText("\n")
    XCTAssertTrue(app.navigationBars["#synthetic"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["search.clear"].tap()
    field.tap()
    field.typeText("reader@example.com")
    XCTAssertTrue(app.descendants(matching: .any)["search.open"].waitForExistence(timeout: 5))
    attach(app, "search-address")
    app.descendants(matching: .any)["search.open"].firstMatch.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["search.clear"].tap()
    field.tap()
    field.typeText("nsec1")
    XCTAssertTrue(app.descendants(matching: .any)["search.keyRefused"].waitForExistence(timeout: 5))
    XCTAssertFalse((field.value as? String ?? "").contains("nsec"))
    attach(app, "search-key")
  }

  /// Without a relay that searches the screen says so and takes one.
  @MainActor
  func testARelayForSearchesIsEntered() {
    let app = launch("account-no-search")
    let field = openSearch(app)
    field.tap()
    field.typeText("walk\n")
    XCTAssertTrue(app.descendants(matching: .any)["search.noRelay"].waitForExistence(timeout: 5))
    app.swipeUp()
    attach(app, "search-no-relay")
    let relay = app.textFields["search.newRelay"]
    relay.tap()
    relay.typeText("wss://search.example.com\n")
    let destination = app.descendants(matching: .any)["search.destination"]
    XCTAssertTrue(destination.waitForExistence(timeout: 5))
    XCTAssertTrue(destination.label.contains("search.example.com"), destination.label)
    attach(app, "search-relay-entered")
  }

  /// Profile, dragged to the top of the list, is the first tab, and the list stays open.
  @MainActor
  func testTheTabsAreReordered() {
    let app = launch()
    app.openSettings("tabs")
    XCTAssertTrue(app.navigationBars["Tabs"].waitForExistence(timeout: 5))
    attach(app, "tabs-default")
    let handles = app.cells.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
    XCTAssertEqual(handles.count, 5)
    // The rows make room a little after the finger: let go of at once, it lands on the way.
    handles.element(boundBy: 4).press(
      forDuration: 0.6, thenDragTo: handles.element(boundBy: 0), withVelocity: .slow, thenHoldForDuration: 1)
    XCTAssertTrue(app.buttons["tabs.restore"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
    XCTAssertTrue(app.navigationBars["Tabs"].exists, "the list closed when the order changed")
    attach(app, "tabs-reordered")
    app.closeSettings()
    let tabs = app.tabBars.buttons.allElementsBoundByIndex.map(\.label)
    XCTAssertEqual(tabs, ["Profile", "Home", "Mentions", "Messages", "Search"])
    XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
    attach(app, "tabs-reordered-bar")
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 5))
  }

  /// How it looks at a large text size, where one post is taller than the screen: a swipe goes past it.
  @MainActor
  func testTheSearchAtALargeTextSize() {
    let app = launch(size: "UICTContentSizeCategoryAccessibilityXL")
    let field = openSearch(app)
    attach(app, "search-hint-large")
    field.tap()
    field.typeText("author 5")
    XCTAssertTrue(app.descendants(matching: .any)["search.person"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "search-people-large")
    app.buttons["search.clear"].tap()
    field.tap()
    field.typeText("walk")
    XCTAssertTrue(post("for the walk", in: app).waitForExistence(timeout: 5))
    let ask = app.buttons["search.askRelays"]
    for _ in 0..<6 where !(ask.exists && ask.isHittable) { app.swipeUp() }
    XCTAssertTrue(ask.isHittable)
    attach(app, "search-relays-large")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
