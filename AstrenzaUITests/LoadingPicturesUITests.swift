import XCTest

/// Pictures that take three seconds each (docs/spec.md, "While something loads"). No network.
final class LoadingPicturesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// The list is dragged on and held. What comes on the screen by that has its pictures when the finger is lifted: none
  /// that began to load only then could be there.
  @MainActor
  func testPicturesComeWhileTheFingerIsOnTheList() throws {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-late-pictures"]
    app.launch()
    XCTAssertTrue(app.buttons["row.media"].firstMatch.waitForExistence(timeout: 10))
    let list = app.descendants(matching: .any)["timeline.list"]
    list.swipeUp(velocity: .fast)
    var seen: [XCUIScreenshot] = []
    let looks = Timer(timeInterval: 3, repeats: true) { _ in
      MainActor.assumeIsolated { seen.append(XCUIScreen.main.screenshot()) }
    }
    RunLoop.main.add(looks, forMode: .common)
    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).press(
      forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)),
      withVelocity: .slow, thenHoldForDuration: 9)
    looks.invalidate()
    let boxes = app.buttons.matching(identifier: "row.media").allElementsBoundByIndex
      .map { (frame: $0.frame, value: $0.value as? String) }
      .filter { list.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
    for (number, screen) in seen.enumerated() {
      let attachment = XCTAttachment(screenshot: screen)
      attachment.name = "held-\(number)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    XCTAssertFalse(boxes.isEmpty)
    XCTAssertEqual(boxes.count { $0.value == "Loading" }, 0, "pictures waited for the finger to be lifted")
  }
}
