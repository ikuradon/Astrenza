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
