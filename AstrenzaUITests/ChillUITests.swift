import XCTest

/// Chill mode (docs/spec.md) on the synthetic account: each scene in screenshots to look at, the clock and the posts on
/// it, and its end. No network.
final class ChillUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run {
      XCUIDevice.shared.appearance = .light
      XCUIDevice.shared.orientation = .portrait
    }
  }

  /// A tap anywhere ends a scene, also where the status bar was. It sends no list under it to its top.
  @MainActor
  func testASceneFillsTheScreenUntilATap() {
    let app = launch()
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    let picture = list.buttons.matching(identifier: "row.media").firstMatch
    for _ in 0..<4 where !(picture.exists && picture.isHittable) {
      list.swipeUp(velocity: .slow)
      sleep(1)
    }
    XCTAssertTrue(picture.isHittable)
    let place = picture.frame
    app.openSettings("farSide")
    let scene = start("rain", in: app)
    attach(app, "rain-begins")
    XCTAssertEqual(scene.label, "Rainy window")
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 70, dy: 35)).tap()
    XCTAssertTrue(scene.waitForNonExistence(timeout: 4), "a tap does not end it")
    XCTAssertTrue(app.buttons["chill.rain"].isHittable, "the page has moved")
    attach(app, "ended")
    app.closeSettings()
    XCTAssertEqual(picture.frame.minY, place.minY, accuracy: 0.5, "Home has moved")
  }

  /// With both switches the time is there from the start, and a post comes after the line about the end is gone.
  @MainActor
  func testTheClockAndPostsStandOnEveryScene() { walk(launch(), "light") }

  @MainActor
  func testInTheDarkAndInJapanese() { walk(launch(.inJapanese(), .dark), "ja-dark", ["moon"]) }

  @MainActor
  func testAtALargeTextSize() {
    let size = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    walk(launch(.inJapanese(), .light, size), "ja-large", ["fire"])
  }

  /// On its side the whole picture is in the middle.
  @MainActor
  func testOnItsSide() {
    let app = launch()
    app.openSettings("farSide")
    scroll(to: app.switches["chill.posts"], in: app)
    app.turn("chill.posts")
    let scene = start("fire", in: app)
    XCUIDevice.shared.orientation = .landscapeLeft
    sleep(15)
    attach(app, "side")
    scene.tap()
    XCTAssertTrue(scene.waitForNonExistence(timeout: 4))
  }

  /// Nothing moves, as with "Reduce Motion", and the switches still count.
  @MainActor
  func testInLowPowerModeItIsAPicture() {
    let app = launch(.inEnglish(), .light, ["-AstrenzaLowPower", "YES"])
    app.openSettings("farSide")
    let scene = start("rain", in: app)
    XCTAssertEqual(scene.value as? String, "")
    // The line about the end is gone.
    sleep(6)
    let first = scene.screenshot().pngRepresentation
    attach(app, "still")
    sleep(2)
    XCTAssertEqual(scene.screenshot().pngRepresentation, first, "something moves")
    scene.tap()
    XCTAssertTrue(scene.waitForNonExistence(timeout: 2))
  }

  // MARK: -

  @MainActor
  private func walk(_ app: XCUIApplication, _ look: String, _ scenes: [String] = ["rain", "fire", "moon"]) {
    app.openSettings("farSide")
    scroll(to: app.switches["chill.posts"], in: app)
    app.turn("chill.clock")
    app.turn("chill.posts")
    attach(app, "\(look)-page")
    for name in scenes {
      let scene = start(name, in: app)
      attach(app, "\(look)-\(name)-first")
      // One in the simulator takes its time, so not by the second.
      let post = NSPredicate(format: "value CONTAINS 'Synthetic note'")
      wait(for: [expectation(for: post, evaluatedWith: scene)], timeout: 40)
      sleep(2)
      attach(app, "\(look)-\(name)-post")
      scene.tap()
      XCTAssertTrue(scene.waitForNonExistence(timeout: 4))
    }
  }

  @MainActor
  private func scroll(to element: XCUIElement, in app: XCUIApplication, down: Bool = false) {
    for _ in 0..<8 where !(element.exists && element.isHittable) {
      if down { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
    }
  }

  @MainActor
  private func start(_ name: String, in app: XCUIApplication) -> XCUIElement {
    let button = app.buttons["chill.\(name)"]
    // For the largest text a scene may be above the switches.
    scroll(to: button, in: app, down: app.switches["chill.posts"].exists)
    button.tap()
    let scene = app.descendants(matching: .any)["chill.screen"].firstMatch
    XCTAssertTrue(scene.waitForExistence(timeout: 5), "\(name) does not begin")
    sleep(3)
    return scene
  }

  @MainActor
  private func launch(
    _ app: XCUIApplication = .inEnglish(), _ appearance: XCUIDevice.Appearance = .light, _ arguments: [String] = []
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", "account", "-AstrenzaFarSide", "known"] + arguments
    app.launch()
    return app
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "chill-\(name)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
