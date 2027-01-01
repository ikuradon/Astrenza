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
    let app = XCUIApplication.inEnglish()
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

    let relaunched = XCUIApplication.inEnglish()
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
      // One without a timeline of its own.
      app.tabBars.buttons["Messages"].tap()
      XCTAssertTrue(app.navigationBars["Messages"].waitForExistence(timeout: 10))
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
    attach(app, "viewer-open")
    viewer.tap()
    let alt = app.descendants(matching: .any)["media.viewer.alt"].firstMatch
    XCTAssertTrue(alt.waitForExistence(timeout: 5), "the viewer does not show the picture's description")
    XCTAssertTrue(alt.label.contains("A synthetic picture"), alt.label)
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

  /// The space in which the planet of a pull turns (`ListPull.band`).
  static let refreshBand: CGFloat = 74

  /// A pull at the top (decision 0002, "Home on the account's sync"): the planet turns while the fixture's refresh
  /// runs (five seconds), and the refresh's two posts, each taller than twice the band, land above the post that was at
  /// the top while the band is still open, compensated. The refresh then ends away from the list's top and moves nothing:
  /// the posts stay where the pull left them, one band below their resting place, and the pill counts both new posts
  /// (the band shows the end of the older one, less than half of it). The pill's tap shows the newest post at the top,
  /// where the top row rested before the pull.
  @MainActor
  func testHomeShowsTheTimelineAndARefreshBringsNewPosts() throws {
    let app = launch("account")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any)["home.problem"].waitForNonExistence(timeout: 5))
    attach(app, "home-timeline")
    let restingTop = topRowY(list)
    let read = try XCTUnwrap(topPost(list), "no post wholly in the list")
    let olderNewPost = element(app, containing: "Synthetic note 1002")
    let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
    start.press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(olderNewPost.waitForExistence(timeout: 15), "the refresh brought nothing")
    attach(app, "home-refreshed")
    let shown = element(app, containing: read.prefix)
    XCTAssertTrue(shown.exists, "\(read.prefix) is gone")
    let pulled = shown.frame.minY
    XCTAssertEqual(pulled, read.minY + Self.refreshBand, accuracy: 1, "\(read.prefix) is not where the pull left it")
    let pill = app.descendants(matching: .any)["timeline.unreadPill"]
    XCTAssertTrue(pill.waitForExistence(timeout: 2), "no pill after the refresh")
    XCTAssertEqual(pill.label, "2 unread")
    sleep(1)
    XCTAssertEqual(shown.frame.minY, pulled, accuracy: 1, "\(read.prefix) moved after the refresh ended")
    // A refresh still running would hold the newest post a band below the top row's resting place.
    tapPill(app, list, restingTop: restingTop)
    app.buttons["home.diagnostics"].tap()
    XCTAssertTrue(element(app, containing: "Newest events").waitForExistence(timeout: 10))
    attach(app, "home-diagnostics")
  }

  /// A refresh that brings nothing ends at the list's top, and the list goes back over the band to its top; the
  /// fixture's two posts come from the live stream about 100 ms after that end, while the band closes. They wait until
  /// the list rests at its top, then land above the post that was at the top, compensated
  /// (`pullAndCheckThatLatePostsLand`; applied while the band closed, they were compensated and then that return took
  /// the list on to its top, pushing the post down by them, with no pill).
  @MainActor
  func testPostsArrivingWhileTheBandClosesLandAboveThePostBeingRead() throws {
    try pullAndCheckThatLatePostsLand(fixture: "account-late-refresh")
  }

  /// The same with a refresh of about 0.3 s, as with relays that answer at once: the planet still turns for 0.8 s, and the
  /// posts come meanwhile. They land as those of a refresh do, above the post that was at the top while the band is open,
  /// and that post stays where the pull left it.
  @MainActor
  func testPostsArrivingWhileTheBandIsKeptOpenLandAboveThePostBeingRead() throws {
    try pullAndCheckThatLatePostsLand(fixture: "account-quick-refresh", below: Self.refreshBand)
  }

  /// Pulls at the top with a fixture whose refresh ends with nothing stored and whose two posts come about 100 ms
  /// later. The post that was at the top rests `below` where it rested before the pull, within 1 pt, and stays there; the
  /// pill counts both posts, and its tap goes to the newest post (`tapPill`).
  @MainActor
  func pullAndCheckThatLatePostsLand(fixture: String, below: CGFloat = 0) throws {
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
    let rests = read.minY + below
    XCTAssertEqual(shown.frame.minY, rests, accuracy: 1, "\(read.prefix) moved")
    sleep(1)
    XCTAssertEqual(shown.frame.minY, rests, accuracy: 1, "\(read.prefix) moved after the posts landed")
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
    XCTAssertTrue(
      app.descendants(matching: .any)["timeline.unreadPill"].waitForNonExistence(timeout: 5),
      "a followed post is unread")
  }

  /// A refresh whose older post comes in a later batch (two relays answering apart): it lands between the newer post
  /// and the old top, and shows with it when the refresh ends, out of view (the posts' insert scrolled the list away
  /// from the top). The pill counts both posts. Dragged back to the top in small steps, the top row rests where the old
  /// top row did (a refresh still running would hold it a band lower), and nothing is unread there.
  @MainActor
  func testARefreshInTwoPartsShowsBothAndEnds() {
    let app = launch("account-split-refresh")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    let restingTop = topRowY(list)
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(element(app, containing: "Synthetic note 1002").waitForExistence(timeout: 15), "the older post waits")
    let pill = app.descendants(matching: .any)["timeline.unreadPill"]
    XCTAssertTrue(pill.waitForExistence(timeout: 5))
    XCTAssertEqual(pill.label, "2 unread")
    attach(app, "home-split-refreshed")
    // Back to the top in small slow drags: the posts' insert scrolled the list away from its top by their rows' height
    // less the band (about 570 pt on a 6.3-inch screen, where a drag takes the list about 45 pt). Each drag pulls past
    // the top less than a refresh needs. All run, also once the top row rests: a refresh still running would let a
    // drag stop at the resting place mid-scroll, and the last one carries it past.
    for _ in 0..<16 {
      list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
        forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.58)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    let settled = Date().addingTimeInterval(5)
    while Date() < settled && abs(topRowY(list) - restingTop) > 1 { usleep(100_000) }
    attach(app, "home-split-top")
    XCTAssertEqual(
      topRowY(list), restingTop, accuracy: 1,
      "after the drags the list does not rest at its top (a refresh still running holds it a band lower)")
    XCTAssertTrue(pill.waitForNonExistence(timeout: 5), "a post stays unread at the newest post")
    XCTAssertTrue(element(app, containing: "Synthetic note 1003").waitForExistence(timeout: 5))
  }

  @MainActor
  func testThePausedSyncShowsInTheBannerAndTheDiagnostics() {
    let app = launch("account-offline")
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    let banner = app.descendants(matching: .any)["home.problem"]
    XCTAssertTrue(banner.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Paused: no network").waitForExistence(timeout: 5))
    attach(app, "home-banner")
    banner.tap()
    XCTAssertTrue(element(app, containing: "Newest events").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Paused: no network").waitForExistence(timeout: 5))
    attach(app, "diagnostics-paused")
  }
}
