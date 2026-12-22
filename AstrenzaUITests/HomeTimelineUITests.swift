import XCTest

/// Home on the synthetic fixture (`-AstrenzaAccountFixture`, debug builds): the home timeline from the fixture's
/// store, pull-to-refresh spinning while the fixture's refresh runs and bringing "N new", the sync's status in the
/// diagnostics, and a paused sync shown in the banner. No network; synthetic posts only.
final class HomeTimelineUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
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

  /// Another tab and back: the post being read is at the same place within 1 pt, each time, and the pill counts the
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
    let pill = app.descendants(matching: .any)["timeline.unreadPill"]
    let unread = pill.exists ? pill.label : nil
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
      XCTAssertEqual(pill.exists ? pill.label : nil, unread, "round \(round): the unread count changed")
    }
    attach(app, "tabs-after")
  }

  /// A picture's box opens the full-screen viewer over the list, and its close button closes it: the viewer is an
  /// overlay, so the list under it stays mounted, and the box and the post being read are where they were, within
  /// half a point. A full-screen cover would take Home out of the window, stop its timeline and save its position.
  @MainActor
  func testAPictureOpensTheViewerOverTheListAndClosingKeepsTheList() throws {
    let app = launch("account")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    let top = app.navigationBars.firstMatch.frame.maxY
    let bottom = app.tabBars.firstMatch.frame.minY
    let box = list.buttons.matching(identifier: "row.media").firstMatch
    for _ in 0..<4 where !(box.exists && box.frame.minY > top + 4 && box.frame.maxY < bottom - 4) {
      list.swipeUp(velocity: .slow)
      sleep(2)
    }
    XCTAssertTrue(box.exists && box.frame.minY > top + 4 && box.frame.maxY < bottom - 4, "no picture between the bars")
    let frame = box.frame
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    attach(app, "viewer-before")
    box.tap()
    let viewer = app.descendants(matching: .any)["media.viewer"]
    XCTAssertTrue(viewer.waitForExistence(timeout: 5), "no viewer")
    XCTAssertTrue(element(app, containing: "A synthetic picture").exists, "the viewer shows the picture's alt")
    attach(app, "viewer-open")
    app.buttons["media.viewer.close"].tap()
    XCTAssertTrue(viewer.waitForNonExistence(timeout: 5), "the viewer stayed")
    sleep(1)
    attach(app, "viewer-closed")
    XCTAssertEqual(box.frame.minY, frame.minY, accuracy: 0.5, "the box moved")
    XCTAssertEqual(box.frame.height, frame.height, accuracy: 0.5, "the box changed height")
    let after = try XCTUnwrap(topPost(list), "no post wholly in the list after the viewer")
    XCTAssertEqual(after.prefix, read.prefix, "another post is read")
    XCTAssertEqual(after.minY, read.minY, accuracy: 0.5, "\(read.prefix) moved")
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
    let pill = app.descendants(matching: .any)["timeline.unreadPill"]
    XCTAssertTrue(pill.waitForExistence(timeout: 2), "no pill after the refresh")
    XCTAssertEqual(pill.label, "2 unread")
    sleep(1)
    XCTAssertEqual(shown.frame.minY, pulled, accuracy: 1, "\(read.prefix) moved after the refresh ended")
    // A control still refreshing would hold the newest post a band below the top row's resting place.
    tapPill(app, list, restingTop: restingTop)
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
  /// pill's tap would show nothing).
  @MainActor
  func testPostsArrivingDuringTheBounceLandAboveThePostBeingRead() throws {
    try pullAndCheckThatLatePostsLand(fixture: "account-bounce-refresh")
  }

  /// Pulls at the top with a fixture whose refresh ends with nothing stored and whose two posts come about 100 ms
  /// later. The post that was at the top rests where it rested before the pull, within 1 pt, and stays there; the pill
  /// counts both posts, and its tap goes to the newest post (`tapPill`).
  @MainActor
  func pullAndCheckThatLatePostsLand(fixture: String) throws {
    let app = launch(fixture)
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    let restingTop = topRowY(list)
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    let pill = app.descendants(matching: .any)["timeline.unreadPill"]
    XCTAssertTrue(pill.waitForExistence(timeout: 10), "no pill: the new posts landed on screen")
    attach(app, "\(fixture)-refreshed")
    XCTAssertEqual(pill.label, "2 unread")
    let shown = element(app, containing: read.prefix)
    XCTAssertTrue(shown.exists, "\(read.prefix) is gone")
    XCTAssertEqual(shown.frame.minY, read.minY, accuracy: 1, "\(read.prefix) moved")
    sleep(1)
    XCTAssertEqual(shown.frame.minY, read.minY, accuracy: 1, "\(read.prefix) moved after the posts landed")
    tapPill(app, list, restingTop: restingTop)
    attach(app, "\(fixture)-jumped")
  }

  /// A pull at the top that brings nothing, then two posts from the live stream once the list rests there: the list
  /// follows them (spec H6). UIKit's own scroll takes it to the newest one, which rests where the top row did, with no
  /// pill, and stays there.
  @MainActor
  func testTheListFollowsNewPostsAfterThePullAtItsTop() {
    let app = launch("account-live")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    let restingTop = topRowY(list)
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    let newest = element(app, containing: "Synthetic note 1003")
    XCTAssertTrue(newest.waitForExistence(timeout: 10), "the newest post did not scroll in")
    sleep(1)
    attach(app, "home-followed")
    XCTAssertEqual(topRowY(list), restingTop, accuracy: 1, "the list does not rest at its top")
    XCTAssertTrue(newest.isHittable, "the newest post is not on screen")
    XCTAssertFalse(app.descendants(matching: .any)["timeline.unreadPill"].exists, "a followed post is unread")
  }

  /// A pull held 1.5 s before the lift, with a refresh that stores two posts 0.45 s in, while the finger still holds the
  /// list (`account-early-refresh`): they land above the top post, compensated, and after the lift the list rests with
  /// part of the control's band shown (on the default simulator; 12 pt as traced). Five seconds later the refresh ends
  /// with nothing more, and UIKit takes the list over that part back to the content's top. Two posts from the live
  /// stream about 100 ms after the end wait for that return, then land above the post being read, compensated. The
  /// pull's own motion is not judged (its coast ends wherever the lift leaves it), only what follows: the newer early
  /// post, at the top, is not below where the top row's text rested before the pull (the return ends at the content's
  /// top, or the list rests below the band) and stays where it is; the old top post is still in the list, below the
  /// early posts; the pill counts the two late posts, unseen above; the pill's tap shows the newest. Applied during
  /// the return, the late posts were undone by its next frame and showed at the top, with no pill, pushing the old top
  /// post out of the list.
  @MainActor
  func testPostsArrivingWhileAPartOfTheBandClosesLandAboveThePostBeingRead() throws {
    let app = launch("account-early-refresh")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    let restingTop = topRowY(list)
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    let early = element(app, containing: "Synthetic note 505:")
    let earlyOlder = element(app, containing: "Synthetic note 504:")
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 1.5)
    let pill = app.descendants(matching: .any)["timeline.unreadPill"]
    XCTAssertTrue(pill.waitForExistence(timeout: 10), "no pill: the late posts landed on screen")
    attach(app, "early-refresh-refreshed")
    XCTAssertEqual(pill.label, "2 unread")
    XCTAssertTrue(early.exists, "the early post is gone")
    let reading = early.frame.minY
    XCTAssertLessThanOrEqual(reading, read.minY + 1, "the early post is below where the top row's text rested")
    let old = element(app, containing: read.prefix)
    XCTAssertTrue(old.exists, "\(read.prefix) left the list")
    XCTAssertTrue(earlyOlder.exists, "the older early post is gone")
    XCTAssertGreaterThan(old.frame.minY, earlyOlder.frame.minY, "\(read.prefix) is not below the early posts")
    sleep(1)
    XCTAssertEqual(early.frame.minY, reading, accuracy: 1, "the early post moved after the late posts landed")
    tapPill(app, list, restingTop: restingTop)
    attach(app, "early-refresh-jumped")
  }

  /// A refresh whose older post comes in a later batch (two relays answering apart): it lands between the newer post
  /// and the old top, on screen, and waits (R11). The control still ends once the refresh's batches reached the list,
  /// out of view (the newer post's insert scrolled the list away from the top), with nothing left turning: the pull
  /// returns once the app is idle, where a control or spinner still running keeps it busy until XCUITest gives up
  /// (60 s). The pill counts the newer post, not the waiting one. Dragged back to the top in six small steps, the top row
  /// rests where the old top row did (a control still refreshing would hold it 60 pt lower), nothing is unread there, and
  /// the waiting post still waits.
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
    let pill = app.descendants(matching: .any)["timeline.unreadPill"]
    XCTAssertTrue(pill.waitForExistence(timeout: 5))
    XCTAssertEqual(pill.label, "1 unread")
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
    XCTAssertTrue(pill.waitForNonExistence(timeout: 5), "a post stays unread at the newest post")
    XCTAssertFalse(older.exists, "the older post applied on screen")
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
