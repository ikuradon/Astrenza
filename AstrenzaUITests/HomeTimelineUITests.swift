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

  /// UIKit's refresh control's band: what it adds to the content inset while it refreshes. The control is not in the
  /// accessibility tree, so the test cannot read it.
  static let refreshBand: CGFloat = 60

  /// A pull at the top (decision 0002, "Home on the account's sync"): the control spins while the fixture's refresh
  /// runs (five seconds), and the refresh's two posts, each taller than twice the control's band, land above the post
  /// that was at the top while the control is still open, compensated. The control then ends away from the list's top
  /// and moves nothing: the posts stay where the pull left them, one band below their resting place, and the pill
  /// counts both new posts (the band shows the end of the older one, less than half of it). XCUITest reads nothing
  /// while the control spins (it waits for the app to be idle first), so the place the pull left the post is read once
  /// the pull returned, as its resting place plus the band (UIKit's bounce rests a third of a point past it), and
  /// again a second later. The pill's tap shows the newest post at the top, where the top row rested before the pull.
  @MainActor
  func testHomeShowsTheTimelineAndARefreshBringsNewPosts() throws {
    let app = launch("account")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    XCTAssertFalse(app.descendants(matching: .any)["home.problem"].exists)
    attach(app, "home-timeline")
    let restingTop = topRowY(list)
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    let newPost = element(app, containing: "Synthetic note 1003")
    let olderNewPost = element(app, containing: "Synthetic note 1002")
    let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
    start.press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    // The gesture returns once the app is idle: the spinning control keeps it busy until the fixture's refresh (five
    // seconds) returned and its posts landed, so they are there when it returns: the end of the older one in the band,
    // the newer one above the screen. A control that stops before the refresh ends lets it return first, without them
    // (checked with a refresh action that does not wait).
    attach(app, "home-refreshed")
    XCTAssertTrue(olderNewPost.exists, "the pull returned before the refresh ended: the control stopped while it ran")
    let shown = element(app, containing: read.prefix)
    XCTAssertTrue(shown.exists, "\(read.prefix) is gone")
    let pulled = shown.frame.minY
    XCTAssertEqual(pulled, read.minY + Self.refreshBand, accuracy: 1, "\(read.prefix) is not where the pull left it")
    let pill = app.descendants(matching: .any)["timeline.pendingIndicator"]
    XCTAssertTrue(pill.waitForExistence(timeout: 2), "no pill after the refresh")
    XCTAssertTrue(pill.label.contains("2 new"), pill.label)
    sleep(1)
    XCTAssertEqual(shown.frame.minY, pulled, accuracy: 1, "\(read.prefix) moved after the refresh ended")
    pill.tap()
    XCTAssertEqual(shown.frame.minY, pulled, accuracy: 1, "the pill's tap moved \(read.prefix)")
    // Acknowledged, both new posts are still unread; the badge's tap jumps to the newest. A control still refreshing
    // would hold it a band below the top row's resting place.
    let badge = app.descendants(matching: .any)["timeline.unreadBadge"]
    XCTAssertTrue(badge.waitForExistence(timeout: 2), "no unread badge after the pill's tap")
    XCTAssertEqual(badge.label, "2 unread")
    badge.tap()
    let settled = Date().addingTimeInterval(5)
    while Date() < settled && abs(topRowY(list) - restingTop) > 1 { usleep(100_000) }
    XCTAssertEqual(topRowY(list), restingTop, accuracy: 1, "the newest post does not rest where the top row did")
    XCTAssertTrue(newPost.exists, "the badge's tap did not show the newest post")
    app.buttons["home.diagnostics"].tap()
    XCTAssertTrue(element(app, containing: "Newest events").waitForExistence(timeout: 10))
    attach(app, "home-diagnostics")
  }

  /// A refresh that brings nothing ends at the list's top, and UIKit closes the control's band, taking the list back to
  /// its top; the fixture's two posts come from the live stream about 100 ms after that end, while the band closes.
  /// They wait until the list rests at its top, then land above the post that was at the top, compensated
  /// (`pullAndCheckThatLatePostsLand`; applied while the band closed, they were compensated and then UIKit's return
  /// took the list on to its top, pushing the post down by them, with no pill).
  @MainActor
  func testPostsArrivingWhileTheBandClosesLandAboveThePostBeingRead() throws {
    try pullAndCheckThatLatePostsLand(fixture: "account-late-refresh")
  }

  /// The same with a refresh of about 0.3 s: it ends while the list still bounces back after the pull's lift, and the
  /// bounce, not an animation of UIKit's own, takes the list back to its top. The posts, about 100 ms later, wait for
  /// the bounce's end and then land (waiting for an animation's end that never comes, they would stay held, and the
  /// badge's tap would show nothing).
  @MainActor
  func testPostsArrivingDuringTheBounceLandAboveThePostBeingRead() throws {
    try pullAndCheckThatLatePostsLand(fixture: "account-bounce-refresh")
  }

  /// Pulls at the top with a fixture whose refresh ends with nothing stored and whose two posts come about 100 ms
  /// later. The post that was at the top rests where it rested before the pull, within 1 pt, and stays there; the pill
  /// counts both posts; its tap moves nothing, and the badge's tap then jumps to the newest post, which rests where the
  /// top row rested: the posts are in the list, not only counted (a post still held keeps the jump waiting too).
  @MainActor
  func pullAndCheckThatLatePostsLand(fixture: String) throws {
    let app = launch(fixture)
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    let restingTop = topRowY(list)
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    let newPost = element(app, containing: "Synthetic note 1003")
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    let pill = app.descendants(matching: .any)["timeline.pendingIndicator"]
    XCTAssertTrue(pill.waitForExistence(timeout: 10), "no pill: the new posts landed on screen")
    attach(app, "\(fixture)-refreshed")
    XCTAssertTrue(pill.label.contains("2 new"), pill.label)
    let shown = element(app, containing: read.prefix)
    XCTAssertTrue(shown.exists, "\(read.prefix) is gone")
    XCTAssertEqual(shown.frame.minY, read.minY, accuracy: 1, "\(read.prefix) moved")
    sleep(1)
    XCTAssertEqual(shown.frame.minY, read.minY, accuracy: 1, "\(read.prefix) moved after the posts landed")
    pill.tap()
    XCTAssertEqual(shown.frame.minY, read.minY, accuracy: 1, "the pill's tap moved \(read.prefix)")
    let badge = app.descendants(matching: .any)["timeline.unreadBadge"]
    XCTAssertTrue(badge.waitForExistence(timeout: 2), "no unread badge after the pill's tap")
    XCTAssertEqual(badge.label, "2 unread")
    badge.tap()
    XCTAssertTrue(newPost.waitForExistence(timeout: 5), "the badge's tap did not show the newest post")
    let settled = Date().addingTimeInterval(5)
    while Date() < settled && abs(topRowY(list) - restingTop) > 1 { usleep(100_000) }
    XCTAssertEqual(topRowY(list), restingTop, accuracy: 1, "the newest post does not rest where the top row did")
    XCTAssertGreaterThan(
      shown.exists ? shown.frame.minY : .infinity, read.minY + 1, "\(read.prefix) is not below the new posts")
    attach(app, "\(fixture)-jumped")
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
    // Back to the top in six small slow drags: the newer post's insert scrolled the list away from its top by its row's
    // height less the band (about 230 pt on a 6.3-inch screen, where the six drags take the list about 330 pt; a
    // narrower screen wraps the post onto more lines). Each drag pulls past the top less than a refresh needs, and the
    // waiting position stays on screen. All six run, also once the top row rests: a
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
