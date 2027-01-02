import XCTest

/// Half of what a tap on the tab that is shown does is iOS' own (docs/spec.md, "Tabs"), so it takes a finger.
extension HomeTimelineUITests {
  /// To the top, and with the next tap back to the post that was being read: in Home, and under the field of Search,
  /// whose list iOS leaves where it is. Posts that come behind another tab give Home its dot until it shows again.
  @MainActor
  func testATapOnTheShownTabGoesToTheTopAndBack() throws {
    let app = launch("account")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    let home = app.tabBars.buttons["Home"]
    try goUpAndBack(app, list, tab: home)

    home.tap()
    XCTAssertTrue(comes { topPost(list)?.prefix == "Synthetic note 39:" }, "not at the top")
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(app.descendants(matching: .any)["timeline.unreadPill"].waitForExistence(timeout: 15))
    XCTAssertNotEqual(home.value as? String, "New posts", "a dot over the list that is shown")
    app.tabBars.buttons["Search"].tap()
    XCTAssertTrue(comes { home.value as? String == "New posts" }, "no dot: \(String(describing: home.value))")
    attach(app, "tab-dot")

    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    // Sent, so that the keyboard leaves the tabs free.
    field.typeText("synthetic note\n")
    XCTAssertTrue(element(app, containing: "Synthetic note").waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    try goUpAndBack(app, app.collectionViews.firstMatch, tab: app.tabBars.buttons["Search"])

    home.tap()
    XCTAssertTrue(comes { home.value as? String != "New posts" }, "the dot stays over the list that is shown")
  }

  @MainActor
  private func goUpAndBack(_ app: XCUIApplication, _ list: XCUIElement, tab: XCUIElement) throws {
    list.swipeUp(velocity: .slow)
    list.swipeUp(velocity: .slow)
    sleep(2)
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    tab.tap()
    XCTAssertTrue(comes { topPost(list)?.prefix != read.prefix }, "the list stays where it is")
    sleep(1)
    attach(app, "\(tab.label)-top")
    tab.tap()
    XCTAssertTrue(
      comes { topPost(list).map { $0.prefix == read.prefix && abs($0.minY - read.minY) <= 1 } ?? false },
      "not back at \(read.prefix)")
    attach(app, "\(tab.label)-back")
  }

  @MainActor
  private func comes(_ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(5)
    while !condition() {
      guard Date() < end else { return false }
      usleep(100_000)
    }
    return true
  }
}
