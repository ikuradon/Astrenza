import XCTest

/// The top of a profile (docs/spec.md, "Profile"): its banner up to the top of the screen, and its avatar, which goes
/// into the bar. On the synthetic account that knows people with a banner of hills, a white one, a black one and none:
/// for those a landscape is drawn. No network.
final class ProfileTopUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run {
      XCUIDevice.shared.appearance = .light
      XCUIDevice.shared.orientation = .portrait
    }
  }

  /// Both open full screen and the list stays where it was. Scrolled, both tabs show the same top.
  @MainActor
  func testTheBannerAndTheAvatarOpenAndTheAvatarGoesIntoTheBar() {
    let app = launch()
    open(app, "Example Author 2")
    let name = app.descendants(matching: .any)["profile.header"].staticTexts["Example Author 2"]
    let place = name.frame
    attach(app, "profile-top")
    let picture = app.images["media.viewer.picture"]
    for button in ["profile.banner", "profile.avatar"] {
      app.buttons[button].tap()
      XCTAssertTrue(picture.waitForExistence(timeout: 5), "\(button) opened nothing")
      attach(app, button.replacing(".", with: "-") + "-open")
      drag(app, up: -260)
      XCTAssertTrue(app.descendants(matching: .any)["media.viewer"].waitForNonExistence(timeout: 5))
      XCTAssertEqual(name.frame, place, "the list moved")
    }
    drag(app, up: 60)
    attach(app, "profile-top-on-the-way")
    app.descendants(matching: .any)["profile.tab.replies"].tap()
    attach(app, "profile-top-on-the-way-replies")
    drag(app, up: 200)
    attach(app, "profile-top-in-the-bar")
    XCTAssertTrue(app.navigationBars["Example Author 2"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
  }

  /// The time above the banner can be read on any colours.
  @MainActor
  func testABlackAndAWhiteBannerAndALandscape() {
    for appearance in [XCUIDevice.Appearance.light, .dark] {
      let app = launch(appearance: appearance)
      let name = appearance == .light ? "light" : "dark"
      for (author, banner) in [("Example Author 3", "white"), ("Example Author 4", "black")] {
        open(app, author)
        attach(app, "banner-\(banner)-\(name)")
        drag(app, up: 60)
        attach(app, "banner-\(banner)-\(name)-scrolled")
        app.navigationBars.buttons.firstMatch.tap()
      }
      app.swipeUp()
      open(app, "Example Author 5")
      XCTAssertTrue(app.buttons["profile.banner"].waitForExistence(timeout: 10))
      attach(app, "landscape-\(name)")
      app.buttons["profile.banner"].tap()
      XCTAssertTrue(app.images["media.viewer.picture"].waitForExistence(timeout: 10), "the landscape opened nothing")
      sleep(1)
      attach(app, "landscape-\(name)-open")
      drag(app, up: -260)
      XCTAssertTrue(app.descendants(matching: .any)["media.viewer"].waitForNonExistence(timeout: 5))
      app.terminate()
    }
  }

  @MainActor
  func testTheTopWithLargeTextOnItsSideAndInJapanese() {
    var app = launch(size: "UICTContentSizeCategoryAccessibilityXXXL", appearance: .dark)
    open(app, "Example Author 2")
    attach(app, "profile-top-dark-large")
    drag(app, up: 250)
    attach(app, "profile-top-dark-large-in-the-bar")
    app.terminate()

    app = launch(in: .inJapanese())
    app.tabBars.buttons["プロフィール"].tap()
    XCTAssertTrue(app.buttons["バナー画像"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["アイコン画像"].waitForExistence(timeout: 5))
    attach(app, "profile-top-japanese")
    XCUIDevice.shared.orientation = .landscapeLeft
    sleep(2)
    attach(app, "profile-top-on-its-side")
    drag(app, up: 150)
    attach(app, "profile-top-on-its-side-in-the-bar")
  }

  /// On mobile data the pictures wait for a tap, which opens nothing yet.
  @MainActor
  func testOnMobileDataTheFirstTapLoads() {
    let app = launch("account-banners-mobile")
    open(app, "Example Author 2")
    let load = app.buttons["profile.avatar"]
    XCTAssertEqual(load.label, "Load pictures")
    attach(app, "profile-top-mobile-data")
    load.tap()
    XCTAssertFalse(app.descendants(matching: .any)["media.viewer"].waitForExistence(timeout: 2))
  }

  @MainActor
  private func launch(
    _ fixture: String = "account-banners", in app: XCUIApplication = .inEnglish(), size: String? = nil,
    appearance: XCUIDevice.Appearance = .light
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(app.buttons["row.name"].firstMatch.waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func open(_ app: XCUIApplication, _ person: String) {
    let name = app.buttons.matching(identifier: "row.name")
      .matching(NSPredicate(format: "label CONTAINS %@", person)).firstMatch
    let bottom = app.tabBars.firstMatch.frame.minY
    for _ in 0..<8 where !(name.exists && name.isHittable && name.frame.maxY < bottom) { app.swipeUp(velocity: .slow) }
    name.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10), "\(person)")
    sleep(1)
  }

  /// The finger rests before it is lifted, so the list stays where it left it.
  @MainActor
  private func drag(_ app: XCUIApplication, up: CGFloat) {
    let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: up > 0 ? 0.75 : 0.5))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -up)), withVelocity: .slow,
      thenHoldForDuration: 0.5)
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
