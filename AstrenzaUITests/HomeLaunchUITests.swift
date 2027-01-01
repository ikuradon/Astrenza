import XCTest

/// Launch from the stored discovery snapshot on the synthetic fixture (decision 0002, M2b-L): with a stored result the
/// timeline shows at once, without the loading card, while discovery runs again in the background; without one the
/// card shows; and a background result with one more follow rebuilds the timeline with the post being read in place.
/// No network; synthetic posts only.
final class HomeLaunchUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func launch(_ fixture: String) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    app.launch()
    return app
  }

  @MainActor
  func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// The topmost post wholly in the list: its "Synthetic note N:" and the top of its text.
  @MainActor
  func topPost(_ list: XCUIElement) -> (prefix: String, minY: CGFloat)? {
    let texts = list.descendants(matching: .staticText)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Synthetic note ")).allElementsBoundByIndex
    let frame = list.frame
    let inside = texts.map { ($0.label, $0.frame) }.filter { $0.1.minY >= frame.minY + 1 && $0.1.maxY <= frame.maxY }
    guard let top = inside.min(by: { $0.1.minY < $1.1.minY }), let colon = top.0.firstIndex(of: ":") else { return nil }
    return (String(top.0[...colon]), top.1.minY)
  }

  /// A cold launch with a stored result: the list comes, and the loading card is never seen on the way; the
  /// diagnostics say the result is the stored one and that discovery runs again in the background.
  @MainActor
  func testAColdLaunchWithASnapshotShowsTheTimelineWithoutTheCard() {
    let app = launch("account-snapshot")
    let list = app.descendants(matching: .any)["timeline.list"]
    let card = app.descendants(matching: .any)["home.discovery"]
    let deadline = Date().addingTimeInterval(10)
    var cardSeen = false
    while !list.exists && Date() < deadline {
      if card.exists { cardSeen = true }
    }
    XCTAssertTrue(list.waitForExistence(timeout: 5), "no timeline")
    XCTAssertFalse(cardSeen, "the loading card showed although a stored result was in use")
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    XCTAssertTrue(card.waitForNonExistence(timeout: 5))
    attach(app, "launch-snapshot")
    app.buttons["home.diagnostics"].tap()
    XCTAssertTrue(element(app, containing: "stored result").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "running again in the background").waitForExistence(timeout: 5))
    attach(app, "launch-snapshot-diagnostics")
  }

  /// No stored result: discovery runs first, and the loading card stands in for the timeline.
  @MainActor
  func testWithoutASnapshotTheLoadingCardShows() {
    let app = launch("account-no-snapshot")
    let card = app.descendants(matching: .any)["home.discovery"]
    XCTAssertTrue(card.waitForExistence(timeout: 10), "no loading card without a stored result")
    XCTAssertTrue(app.staticTexts["Looking for the people you follow"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForNonExistence(timeout: 5))
    attach(app, "launch-no-snapshot")
  }

  /// The background discovery ends with one more follow, whose posts are newer than every shown one, while Home is on
  /// screen: Home does not change under the reader. Leaving Home (another tab) rebuilds it for the new follows, and
  /// back on Home the post being read is at the same place within 1 pt; the new posts count as unread above it, and the
  /// pill's tap shows them.
  @MainActor
  func testASwapWaitsUntilHomeIsLeftAndKeepsTheReadingPosition() throws {
    let app = launch("account-swap")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    list.swipeUp(velocity: .slow)
    list.swipeUp(velocity: .slow)
    sleep(2)
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    let pill = app.descendants(matching: .any)["timeline.unreadPill"]
    let unread = pill.exists ? pill.label : nil
    XCTAssertFalse(
      element(app, containing: "Synthetic note 2000").exists, "the swap came before the post being read was noted")
    attach(app, "swap-before")
    // The fixture's background discovery ends 15 s after the home sync started; Home stays as it is past that.
    sleep(20)
    attach(app, "swap-waiting")
    XCTAssertEqual(pill.exists ? pill.label : nil, unread, "Home changed under the reader")
    XCTAssertEqual(element(app, containing: read.prefix).frame.minY, read.minY, accuracy: 1, "\(read.prefix) moved")
    app.tabBars.buttons["Mentions"].tap()
    app.tabBars.buttons["Home"].tap()
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline && (pill.exists ? pill.label : nil) == unread { usleep(200_000) }
    XCTAssertNotEqual(pill.exists ? pill.label : nil, unread, "the unread count did not change: no rebuild")
    attach(app, "swap-after")
    let shown = element(app, containing: read.prefix)
    XCTAssertTrue(shown.exists, "\(read.prefix) is gone after the rebuild")
    XCTAssertEqual(shown.frame.minY, read.minY, accuracy: 1, "\(read.prefix) moved across the rebuild")
    XCTAssertTrue(pill.label.contains("3 unread") || unread != nil, pill.label)
    pill.tap()
    XCTAssertTrue(
      element(app, containing: "Synthetic note 2002").waitForExistence(timeout: 10),
      "the new follow's posts are not shown")
    attach(app, "swap-newest")
  }

  /// The same swap, with a row's name tapped instead of another tab: the pushed profile counts as leaving Home, so the
  /// waiting swap rebuilds under it, and back on Home the post being read is where it was.
  @MainActor
  func testAPushedProfileCountsAsLeavingHomeForAWaitingSwap() throws {
    let app = launch("account-swap")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    list.swipeUp(velocity: .slow)
    list.swipeUp(velocity: .slow)
    sleep(2)
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    let pill = app.descendants(matching: .any)["timeline.unreadPill"]
    let unread = pill.exists ? pill.label : nil
    // The fixture's background discovery ends 15 s after the home sync started; Home stays as it is past that.
    sleep(20)
    XCTAssertEqual(pill.exists ? pill.label : nil, unread, "Home changed under the reader")
    // A name between the bars: one under the navigation bar counts as hittable, but the bar takes the tap.
    let top = app.navigationBars.firstMatch.frame.maxY
    let bottom = app.tabBars.firstMatch.frame.minY
    let name = list.buttons.matching(identifier: "row.name").allElementsBoundByIndex.first {
      $0.frame.minY > top + 4 && $0.frame.maxY < bottom - 4
    }
    try XCTUnwrap(name, "no row's name to tap").tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10), "no profile opened")
    attach(app, "swap-profile")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline && (pill.exists ? pill.label : nil) == unread { usleep(200_000) }
    XCTAssertNotEqual(pill.exists ? pill.label : nil, unread, "the unread count did not change: no rebuild")
    attach(app, "swap-back")
    let shown = element(app, containing: read.prefix)
    XCTAssertTrue(shown.exists, "\(read.prefix) is gone after the rebuild")
    XCTAssertEqual(shown.frame.minY, read.minY, accuracy: 1, "\(read.prefix) moved across the rebuild")
  }
}
