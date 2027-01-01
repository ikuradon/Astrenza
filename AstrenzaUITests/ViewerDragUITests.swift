import XCTest

/// What fingers do in the full-screen viewer (docs/spec.md, "A post in a list") on the synthetic account whose newest
/// posts are made for it (`FixtureTimeline.viewed`). No network.
final class ViewerDragUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testATapShowsAndHidesWhatLiesOverThePictureAndASwipeGoesToTheNext() {
    let app = launch()
    boxes(app).firstMatch.tap()
    let picture = app.images["media.viewer.picture"]
    XCTAssertTrue(picture.waitForExistence(timeout: 5))
    let close = app.buttons["media.viewer.close"]
    let alt = app.descendants(matching: .any)["media.viewer.alt"].firstMatch
    XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    XCTAssertTrue(alt.waitForNonExistence(timeout: 5))
    attach(app, "viewer-open")
    let whole = picture.frame
    tapPicture(app)
    XCTAssertTrue(close.waitForExistence(timeout: 5))
    XCTAssertEqual(picture.frame, whole, "the picture moved for the buttons")
    XCTAssertTrue(alt.waitForExistence(timeout: 5))
    XCTAssertLessThan(alt.frame.height, app.frame.height * 0.34)
    attach(app, "viewer-buttons")
    // The long text scrolls, and does not take the viewer along.
    alt.swipeUp()
    XCTAssertTrue(close.waitForExistence(timeout: 5))
    attach(app, "viewer-alt-scrolled")
    tapPicture(app)
    XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    XCTAssertTrue(alt.waitForNonExistence(timeout: 5))

    app.swipeLeft()
    waitUntil(picture, "label == 'Picture'")
    app.swipeLeft()
    waitUntil(picture, "label == 'A strip'")
    attach(app, "viewer-strip")
    // Enlarged, a finger moves it, and neither closes the viewer nor turns the page.
    let strip = picture.frame
    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
    waitUntil { picture.frame.width > strip.width * 1.5 }
    let enlarged = picture.frame
    drag(app, by: CGVector(dx: 0, dy: 250))
    XCTAssertEqual(picture.label, "A strip")
    XCTAssertGreaterThan(picture.frame.minY, enlarged.minY + 100)
    attach(app, "viewer-strip-enlarged")
    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
    waitUntil { abs(picture.frame.width - strip.width) < 1 }
    app.swipeRight()
    waitUntil(picture, "label == 'Picture'")
  }

  @MainActor
  func testADragUpOrDownClosesTheViewerAndTheListStaysWhereItWas() {
    let app = launch()
    let viewer = app.descendants(matching: .any)["media.viewer"]
    let picture = app.images["media.viewer.picture"]
    let box = boxes(app).firstMatch
    let place = box.frame
    box.tap()
    XCTAssertTrue(picture.waitForExistence(timeout: 5))
    sleep(1)
    let whole = picture.frame
    // Too short.
    drag(app, by: CGVector(dx: 10, dy: 60))
    waitUntil { abs(picture.frame.minY - whole.minY) < 0.5 }
    XCTAssertEqual(picture.frame, whole)
    for way in [CGVector(dx: 60, dy: 260), CGVector(dx: -40, dy: -260)] {
      if !viewer.exists { box.tap() }
      XCTAssertTrue(picture.waitForExistence(timeout: 5))
      drag(app, by: way)
      XCTAssertTrue(viewer.waitForNonExistence(timeout: 5))
      XCTAssertEqual(box.frame.minY, place.minY, accuracy: 0.5, "the list moved")
      XCTAssertEqual(box.frame.height, place.height, accuracy: 0.5, "the box changed its height")
      attach(app, "viewer-closed")
    }
  }

  /// The rows of a post's page are others than those of a list.
  @MainActor
  func testAPictureOnAPostsPageGoesBackToItsBoxToo() {
    let app = launch()
    // The empty end of the text opens the post: the strip under it is far higher than its box, and only drawn there.
    app.buttons["Three pictures."].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    let post = app.descendants(matching: .any)["post.opened"]
    XCTAssertTrue(post.waitForExistence(timeout: 10), "no post opened")
    sleep(1)
    let box = post.buttons.matching(identifier: "row.media").firstMatch
    let place = box.frame
    box.tap()
    XCTAssertTrue(app.images["media.viewer.picture"].waitForExistence(timeout: 5))
    drag(app, by: CGVector(dx: 40, dy: 260))
    XCTAssertTrue(app.descendants(matching: .any)["media.viewer"].waitForNonExistence(timeout: 5))
    XCTAssertEqual(box.frame.minY, place.minY, accuracy: 0.5, "the post moved")
    attach(app, "viewer-closed-on-a-posts-page")
  }

  /// It cannot be loaded, so there is only the symbol for it.
  @MainActor
  func testAShortDragOnAPictureThatIsNotThereGoesBackToo() {
    let app = launch("account-videos-mobile")
    // Beside the button that loads the picture, which lies over the middle of both.
    app.buttons["Video: The sun crosses the sky"].coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
    XCTAssertTrue(app.descendants(matching: .any)["media.viewer"].waitForExistence(timeout: 5))
    app.swipeLeft()
    let symbol = app.images["Hills"]
    XCTAssertTrue(symbol.waitForExistence(timeout: 5))
    waitUntil { symbol.frame.minX == 0 }
    let whole = symbol.frame
    drag(app, by: CGVector(dx: 10, dy: 100))
    waitUntil { symbol.frame == whole }
    attach(app, "viewer-symbol-after-a-short-drag")
  }

  @MainActor
  func testAShortDescriptionLeavesTheFingerToWhatIsUnderIt() {
    let app = launch()
    app.buttons["Video: The sun, alone"].tap()
    let viewer = app.descendants(matching: .any)["media.viewer"]
    XCTAssertTrue(viewer.waitForExistence(timeout: 5))
    tapPicture(app)
    let alt = app.descendants(matching: .any)["media.viewer.alt"].firstMatch
    XCTAssertTrue(alt.waitForExistence(timeout: 5))
    alt.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(alt.waitForNonExistence(timeout: 5))
    tapPicture(app)
    XCTAssertTrue(alt.waitForExistence(timeout: 5))
    attach(app, "viewer-short-alt")
    drag(app, from: alt, by: CGVector(dx: 0, dy: -300))
    XCTAssertTrue(viewer.waitForNonExistence(timeout: 5))
  }

  @MainActor
  func testADragSidewaysOnAVideoAloneMovesItsTime() {
    let app = launch()
    let video = app.buttons["Video: The sun, alone"]
    XCTAssertTrue(video.waitForExistence(timeout: 10))
    video.tap()
    XCTAssertTrue(app.descendants(matching: .any)["media.viewer"].waitForExistence(timeout: 5))
    tapPicture(app)
    let time = app.staticTexts["media.viewer.time"]
    XCTAssertTrue(time.waitForExistence(timeout: 20))
    // From its very start to there is less than the slider counts as a movement.
    waitUntil(time, "NOT (label BEGINSWITH '0:00')")
    app.buttons["media.viewer.play"].tap()
    app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0.1)
    waitUntil(time, "label BEGINSWITH '0:01' OR label BEGINSWITH '0:02' OR label BEGINSWITH '0:03'")
    drag(app, by: CGVector(dx: 200, dy: 20))
    waitUntil(time, "label BEGINSWITH '0:10' OR label BEGINSWITH '0:11' OR label BEGINSWITH '0:12'")
    XCTAssertLessThan(app.descendants(matching: .any)["media.viewer.alt"].firstMatch.frame.height, 50)
    attach(app, "viewer-video")
    XCTAssertEqual(app.buttons["media.viewer.play"].label, "Play")
    // The play mark in the middle.
    tapPicture(app)
    waitUntil(app.buttons["media.viewer.play"], "label == 'Pause'")
    drag(app, by: CGVector(dx: 0, dy: 260))
    XCTAssertTrue(app.descendants(matching: .any)["media.viewer"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(video.isHittable)
  }

  @MainActor
  func testTheViewerInTheDarkWithALargeTextAndInJapanese() {
    var app = launch(appearance: .dark, size: "UICTContentSizeCategoryAccessibilityXL")
    boxes(app).firstMatch.tap()
    XCTAssertTrue(app.images["media.viewer.picture"].waitForExistence(timeout: 5))
    tapPicture(app)
    XCTAssertTrue(app.buttons["media.viewer.close"].waitForExistence(timeout: 5))
    attach(app, "viewer-dark-large")
    app.terminate()
    app = launch(in: .inJapanese())
    app.buttons["動画: The sun, alone"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["media.viewer"].waitForExistence(timeout: 5))
    tapPicture(app)
    XCTAssertTrue(app.buttons["閉じる"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["media.viewer.time"].waitForExistence(timeout: 20))
    attach(app, "viewer-japanese")
  }

  @MainActor
  private func launch(
    _ fixture: String = "account-viewer", in app: XCUIApplication = .inEnglish(),
    appearance: XCUIDevice.Appearance = .light, size: String? = nil
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(boxes(app).firstMatch.waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func boxes(_ app: XCUIApplication) -> XCUIElementQuery { app.buttons.matching(identifier: "row.media") }

  /// In the middle of the screen.
  @MainActor
  private func tapPicture(_ app: XCUIApplication) {
    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
  }

  /// From the middle of the screen or of `element`, and the finger rests before it is lifted.
  @MainActor
  private func drag(_ app: XCUIApplication, from element: XCUIElement? = nil, by way: CGVector) {
    let middle = (element ?? app.windows.firstMatch).coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
    middle.press(
      forDuration: 0.05, thenDragTo: middle.withOffset(way), withVelocity: .slow, thenHoldForDuration: 0.5)
  }

  @MainActor
  private func waitUntil(_ element: XCUIElement, _ condition: String) {
    let wait = expectation(for: NSPredicate(format: condition), evaluatedWith: element)
    XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 20), .completed, "\(element) never had: \(condition)")
  }

  @MainActor
  private func waitUntil(_ condition: @escaping @MainActor () -> Bool, line: UInt = #line) {
    let holds = NSPredicate { _, _ in MainActor.assumeIsolated { condition() } }
    let wait = expectation(for: holds, evaluatedWith: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 20), .completed, line: line)
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
