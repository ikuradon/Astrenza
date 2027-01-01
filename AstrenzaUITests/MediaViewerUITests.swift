import XCTest

/// Videos and pictures full screen (docs/spec.md, "A post in a list") on the synthetic account whose newest posts have a
/// clip (`FixtureVideos`). No network.
final class MediaViewerUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testAVideoPlaysThePictureAfterItIsEnlargedAndTheListStaysWhereItWas() {
    let app = launch()
    let video = app.buttons["Video: The sun crosses the sky"]
    XCTAssertTrue(video.waitForExistence(timeout: 10))
    let place = video.frame
    attach(app, "videos-list")
    video.tap()
    let time = showButtons(app)
    // It plays by itself.
    waitUntil(time, "NOT (label BEGINSWITH '0:00')")
    attach(app, "video-plays")
    app.buttons["media.viewer.play"].tap()
    XCTAssertEqual(app.buttons["media.viewer.play"].label, "Play")
    app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0.7)
    waitUntil(time, "label BEGINSWITH '0:13' OR label BEGINSWITH '0:14' OR label BEGINSWITH '0:15'")
    app.buttons["media.viewer.mute"].tap()
    XCTAssertEqual(app.buttons["media.viewer.mute"].label, "Unmute")
    attach(app, "video-paused")

    app.buttons["media.viewer.next"].tap()
    let picture = app.images["media.viewer.picture"]
    XCTAssertTrue(picture.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["media.viewer.next"].isEnabled)
    let whole = picture.frame
    attach(app, "picture-whole")
    picture.pinch(withScale: 2.5, velocity: 3)
    XCTAssertGreaterThan(picture.frame.width, whole.width * 1.5)
    attach(app, "picture-enlarged")
    let enlarged = picture.frame
    app.swipeLeft()
    XCTAssertLessThan(picture.frame.minX, enlarged.minX, "an enlarged picture does not move")
    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
    waitUntilWhole(picture, whole)
    picture.doubleTap()
    XCTAssertGreaterThan(picture.frame.width, whole.width * 1.5)

    // Back at the video, which waits for a tap, and at the picture, which is whole again.
    app.buttons["media.viewer.previous"].tap()
    XCTAssertTrue(time.waitForNonExistence(timeout: 5))
    attach(app, "video-waits")
    app.buttons["media.viewer.next"].tap()
    XCTAssertEqual(picture.frame.width, whole.width, accuracy: 1)

    app.buttons["media.viewer.close"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["media.viewer"].waitForNonExistence(timeout: 5))
    XCTAssertEqual(video.frame.minY, place.minY, accuracy: 0.5, "the list moved")
    XCTAssertEqual(video.frame.height, place.height, accuracy: 0.5, "the box changed its height")
  }

  /// UIKit scrolls a list to its top although the viewer covers it.
  @MainActor
  func testATapOnTheStatusBarLeavesTheListUnderTheViewerWhereItIs() {
    let app = launch()
    let video = app.buttons["Video: The sun crosses the sky"]
    XCTAssertTrue(video.waitForExistence(timeout: 10))
    let top = video.frame.minY
    scrollALittle(app)
    let place = video.frame.minY
    XCTAssertLessThan(place, top - 30, "the list did not scroll")
    video.tap()
    showButtons(app)
    tapStatusBar(app)
    app.buttons["media.viewer.next"].tap()
    XCTAssertTrue(app.images["media.viewer.picture"].waitForExistence(timeout: 5))
    tapStatusBar(app)
    app.buttons["media.viewer.close"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["media.viewer"].waitForNonExistence(timeout: 5))
    XCTAssertEqual(video.frame.minY, place, accuracy: 0.5, "the list moved")
    // Without the viewer the tap is the list's again.
    tapStatusBar(app)
    let isAtTop = NSPredicate { _, _ in MainActor.assumeIsolated { abs(video.frame.minY - top) < 1 } }
    let wait = expectation(for: isAtTop, evaluatedWith: video)
    XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 20), .completed, "the list did not scroll to its top")
  }

  @MainActor
  func testAVideoThatCannotBePlayedSaysSo() {
    let app = launch()
    let video = app.buttons.matching(NSPredicate(format: "identifier == 'row.media' AND label == 'Video'")).firstMatch
    XCTAssertTrue(video.waitForExistence(timeout: 10))
    video.tap()
    XCTAssertTrue(app.staticTexts["media.viewer.problem"].waitForExistence(timeout: 20))
    XCTAssertTrue(app.buttons["media.viewer.browser"].isHittable)
    attach(app, "video-problem")
    app.buttons["media.viewer.close"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["media.viewer"].waitForNonExistence(timeout: 5))
  }

  /// The picture beside the video still waits for a tap of its own.
  @MainActor
  func testOnMobileDataATapOnAVideoPlaysIt() {
    let app = launch("account-videos-mobile")
    let video = app.buttons["Video: The sun crosses the sky"]
    XCTAssertTrue(video.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Load"].waitForExistence(timeout: 5))
    // Not on the button that loads the picture, which lies over the middle of both.
    video.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
    let time = showButtons(app)
    waitUntil(time, "NOT (label BEGINSWITH '0:00')")
    app.buttons["media.viewer.close"].tap()
    XCTAssertTrue(app.buttons["Load"].waitForExistence(timeout: 5))
  }

  @MainActor
  func testTheViewerInTheDarkWithALargeText() {
    let app = launch(appearance: .dark, "UICTContentSizeCategoryAccessibilityXL")
    let video = app.buttons["Video: The sun crosses the sky"]
    XCTAssertTrue(video.waitForExistence(timeout: 10))
    attach(app, "videos-list-dark-large")
    video.tap()
    showButtons(app)
    attach(app, "video-dark-large")
    app.buttons["media.viewer.next"].tap()
    XCTAssertTrue(app.images["media.viewer.picture"].waitForExistence(timeout: 5))
    attach(app, "picture-dark-large")
  }

  @MainActor
  private func launch(
    _ fixture: String = "account-videos", appearance: XCUIDevice.Appearance = .light, _ size: String? = nil
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    return app
  }

  /// The time of the video, once it is there to be controlled.
  @MainActor @discardableResult
  private func showButtons(_ app: XCUIApplication) -> XCUIElement {
    let viewer = app.descendants(matching: .any)["media.viewer"]
    XCTAssertTrue(viewer.waitForExistence(timeout: 5))
    XCTAssertTrue(
      app.buttons["media.viewer.close"].waitForNonExistence(timeout: 5), "the buttons are there before a tap")
    viewer.tap()
    let time = app.staticTexts["media.viewer.time"]
    XCTAssertTrue(time.waitForExistence(timeout: 20))
    return time
  }

  @MainActor
  private func scrollALittle(_ app: XCUIApplication) {
    let edge = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7))
    edge.press(
      forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 0, dy: -90)), withVelocity: .slow,
      thenHoldForDuration: 0.3)
  }

  /// On the clock.
  @MainActor
  private func tapStatusBar(_ app: XCUIApplication) {
    app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 70, dy: 35)).tap()
  }

  @MainActor
  private func waitUntil(_ element: XCUIElement, _ condition: String) {
    let wait = expectation(for: NSPredicate(format: condition), evaluatedWith: element)
    XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 20), .completed, "\(element) never had: \(condition)")
  }

  @MainActor
  private func waitUntilWhole(_ picture: XCUIElement, _ whole: CGRect) {
    let isWhole = NSPredicate { _, _ in MainActor.assumeIsolated { abs(picture.frame.width - whole.width) < 1 } }
    let wait = expectation(for: isWhole, evaluatedWith: picture)
    XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 20), .completed, "a double tap did not show it whole")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
