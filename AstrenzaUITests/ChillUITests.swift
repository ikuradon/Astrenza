import XCTest

/// Chill mode (docs/spec.md) on the synthetic account: a scene fills the screen until a tap. No network.
final class ChillUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.orientation = .portrait }
  }

  /// A tap anywhere ends a scene, also where the status bar was. It sends no list under it to its top. Turned on its
  /// side the phone still shows all of the scene, until a tap there.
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

    app.openSettings("farSide")
    let onItsSide = start("fire", in: app)
    XCUIDevice.shared.orientation = .landscapeLeft
    let isWide = NSPredicate { _, _ in onItsSide.frame.width > onItsSide.frame.height }
    XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: isWide, evaluatedWith: nil)], timeout: 10), .completed)
    attach(app, "side")
    onItsSide.tap()
    XCTAssertTrue(onItsSide.waitForNonExistence(timeout: 4))
  }

  // MARK: -

  @MainActor
  private func start(_ name: String, in app: XCUIApplication) -> XCUIElement {
    let button = app.buttons["chill.\(name)"]
    for _ in 0..<8 where !(button.exists && button.isHittable) { app.swipeUp(velocity: .slow) }
    button.tap()
    let scene = app.descendants(matching: .any)["chill.screen"].firstMatch
    XCTAssertTrue(scene.waitForExistence(timeout: 5), "\(name) does not begin")
    sleep(3)
    return scene
  }

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account", "-AstrenzaFarSide", "known"]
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
