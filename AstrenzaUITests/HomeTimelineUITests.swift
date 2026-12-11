import XCTest

/// Home on the synthetic fixture (`-AstrenzaAccountFixture`, debug builds): the home timeline from the fixture's
/// store, pull-to-refresh spinning while the fixture's refresh runs and bringing "N new", the sync's status in the
/// diagnostics, and a paused sync shown in the banner. No network; synthetic posts only.
final class HomeTimelineUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func launch(_ fixture: String) -> XCUIApplication {
    let app = XCUIApplication()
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

  /// The top of the list's highest row.
  @MainActor
  func topRowY(_ list: XCUIElement) -> CGFloat {
    list.cells.allElementsBoundByIndex.map(\.frame.minY).min() ?? .infinity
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

  /// UX-2 across a real relaunch (decision 0002): the reader scrolls down; the app goes to the background, which saves
  /// the position in the account store's tables (here the fixture's positions file, `-AstrenzaFixturePositions`), and
  /// is terminated. Launched again, the same post is at the top of the list, at the same place within 1 pt.
  @MainActor
  func testARelaunchRestoresTheReadingPosition() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-AstrenzaAccountFixture", "account", "-AstrenzaFixturePositions", "fresh"]
    app.launch()
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    list.swipeUp(velocity: .slow)
    list.swipeUp(velocity: .slow)
    sleep(2)
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    attach(app, "relaunch-before")
    XCUIDevice.shared.press(.home)
    sleep(2)
    app.terminate()

    let relaunched = XCUIApplication()
    relaunched.launchArguments += ["-AstrenzaAccountFixture", "account", "-AstrenzaFixturePositions", "kept"]
    relaunched.launch()
    let restored = element(relaunched, containing: read.prefix)
    XCTAssertTrue(restored.waitForExistence(timeout: 10), "\(read.prefix) not shown after the relaunch")
    attach(relaunched, "relaunch-after")
    XCTAssertEqual(restored.frame.minY, read.minY, accuracy: 1, "\(read.prefix) moved across the relaunch")
  }

  /// Another tab and back: the post being read is at the same place within 1 pt, each time, and the badge counts the
  /// same unread posts. A list rebuilt on the same source fails here; a Home model rebuilt with its run would restore
  /// the same place, so `AccountTabsModelTests` checks that the tabs keep the model and start no run.
  @MainActor
  func testSwitchingTabsKeepsTheReadingPosition() throws {
    let app = launch("account")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    list.swipeUp(velocity: .slow)
    list.swipeUp(velocity: .slow)
    sleep(2)
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    let badge = app.descendants(matching: .any)["timeline.unreadBadge"]
    let unread = badge.exists ? badge.label : nil
    attach(app, "tabs-before")
    for round in 1...3 {
      app.tabBars.buttons["Settings"].tap()
      XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
      XCTAssertFalse(list.exists && list.isHittable, "round \(round): Home stayed on screen")
      app.tabBars.buttons["Home"].tap()
      XCTAssertTrue(list.waitForExistence(timeout: 10))
      let shown = element(app, containing: read.prefix)
      XCTAssertTrue(shown.waitForExistence(timeout: 5), "round \(round): \(read.prefix) is gone")
      XCTAssertEqual(shown.frame.minY, read.minY, accuracy: 1, "round \(round): \(read.prefix) moved")
      XCTAssertEqual(badge.exists ? badge.label : nil, unread, "round \(round): the unread count changed")
    }
    attach(app, "tabs-after")
  }

  @MainActor
  func testHomeShowsTheTimelineAndARefreshBringsNewPosts() {
    let app = launch("account")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    XCTAssertFalse(app.descendants(matching: .any)["home.problem"].exists)
    attach(app, "home-timeline")
    let restingTop = topRowY(list)
    let newPost = element(app, containing: "Synthetic note 1003")
    let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
    start.press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    // The gesture returns once the app is idle: the spinning control keeps it busy until the fixture's refresh (five
    // seconds) returned and stored its posts, so they are there when it returns. A control that stops before the
    // refresh ends lets it return first, without them (checked with a refresh action that does not wait).
    attach(app, "home-refreshed")
    XCTAssertTrue(newPost.exists, "the pull returned before the refresh ended: the control stopped while it ran")
    let pill = app.descendants(matching: .any)["timeline.pendingIndicator"]
    if pill.waitForExistence(timeout: 2) {
      XCTAssertTrue(pill.label.contains("2 new"), pill.label)
      pill.tap()
    }
    let settled = Date().addingTimeInterval(5)
    while Date() < settled && topRowY(list) > restingTop + 1 { usleep(100_000) }
    XCTAssertEqual(topRowY(list), restingTop, accuracy: 1, "the control kept spinning after the refresh ended")
    app.buttons["home.diagnostics"].tap()
    XCTAssertTrue(element(app, containing: "Newest events").waitForExistence(timeout: 10))
    attach(app, "home-diagnostics")
  }

  /// A refresh whose older post comes in a later batch (two relays answering apart): it lands between the newer post
  /// and the old top, on screen, and waits (R11). The control still ends once the refresh's batches reached the list,
  /// out of view (the newer post's insert scrolled the list away from the top), with nothing left turning: the pull
  /// returns once the app is idle, where a control or spinner still running keeps it busy until XCUITest gives up
  /// (60 s). The pill counts the waiting post. Dragged back to the top in six small steps, the top row rests where the old
  /// top row did (a control still refreshing would hold it 60 pt lower), and the pill's tap shows the waiting post.
  @MainActor
  func testARefreshWhoseOlderPostWaitsStillEnds() {
    let app = launch("account-split-refresh")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    let restingTop = topRowY(list)
    let pulled = Date()
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertLessThan(Date().timeIntervalSince(pulled), 30, "the app stayed busy after the refresh ended")
    XCTAssertTrue(element(app, containing: "Synthetic note 1003").waitForExistence(timeout: 5))
    let pill = app.descendants(matching: .any)["timeline.pendingIndicator"]
    XCTAssertTrue(pill.waitForExistence(timeout: 5))
    XCTAssertTrue(pill.label.contains("1 waiting"), pill.label)
    attach(app, "home-split-refreshed")
    let older = element(app, containing: "Synthetic note 1002")
    XCTAssertFalse(older.exists, "the older post applied on screen")
    // Back to the top in six small slow drags: the newer post's insert scrolled the list away from its top, by more on
    // a shorter screen (about 100 pt on a 6.3-inch one, 120 pt on a 4.7-inch one). Each drag pulls past the top less
    // than a refresh needs, and the waiting position stays on screen. All six run, also once the top row rests: a
    // control still refreshing would let a drag stop at the resting place mid-scroll, and the last one carries it past.
    for _ in 0..<6 {
      list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
        forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.58)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    let settled = Date().addingTimeInterval(5)
    while Date() < settled && abs(topRowY(list) - restingTop) > 1 { usleep(100_000) }
    attach(app, "home-split-top")
    XCTAssertEqual(
      topRowY(list), restingTop, accuracy: 1,
      "after six drags the list does not rest at its top (a control still refreshing holds it 60 pt lower)")
    XCTAssertTrue(pill.waitForExistence(timeout: 5))
    XCTAssertFalse(older.exists, "the older post applied on screen")
    pill.tap()
    XCTAssertTrue(older.waitForExistence(timeout: 5), "the pill's tap did not show the waiting post")
    attach(app, "home-split-shown")
  }

  @MainActor
  func testThePausedSyncShowsInTheBannerAndTheDiagnostics() {
    let app = launch("account-offline")
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    let banner = app.descendants(matching: .any)["home.problem"]
    XCTAssertTrue(banner.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Paused: no network").exists)
    attach(app, "home-banner")
    banner.tap()
    XCTAssertTrue(element(app, containing: "Newest events").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Paused: no network").exists)
    attach(app, "diagnostics-paused")
  }
}
