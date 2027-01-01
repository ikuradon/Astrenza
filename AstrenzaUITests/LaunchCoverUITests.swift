import XCTest

/// The start of the app (docs/spec.md, "The start"). The fixture account has a start screen only where the arguments name
/// one. No network.
final class LaunchCoverUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// It gives way to Home, which says what it waits for until the posts are there.
  @MainActor
  func testASlowStartSaysWhatItWaitsForUntilThePostsAreThere() {
    openSlowly(.inEnglish(), .light, "light", says: "Opening your posts")
    openSlowly(
      .inEnglish(), .dark, "dark-large", size: "UICTContentSizeCategoryAccessibilityXXXL", says: "Opening your posts")
  }

  @MainActor
  func testASlowStartSpeaksJapanese() {
    openSlowly(.inJapanese(), .light, "ja", says: "投稿を読み込み中…")
  }

  /// Whatever it shows, Home is there after it, and takes taps.
  @MainActor
  func testAStartScreenGivesWayToHome() {
    open(.inEnglish(), "light")
    open(.inEnglish(), "stars+slit")
    open(.inJapanese(), "race")
    open(.inJapanese(), "tonight", .dark, size: "UICTContentSizeCategoryAccessibilityXXXL")
    open(.inEnglish(), "still", .dark)
    open(.inJapanese(), "light+cake")
    open(.inJapanese(), "moon+land+cake", .dark)
    // Another look and text size than the phone's were chosen in the settings.
    open(
      .inEnglish(), "moon",
      chosen: ["-appearance", "dark", "-textSize", "UICTContentSizeCategoryXXXL"])
  }

  /// Without the tap it would stand for as long as it can.
  @MainActor
  func testATapEndsAStartScreen() {
    let app = launch(.inEnglish(), ["-AstrenzaLaunchShow", "sunrise", "-AstrenzaLaunchStands", "3"], .light)
    let began = Date()
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.descendants(matching: .any)["launch.cover"].waitForNonExistence(timeout: 2))
    XCTAssertTrue(app.buttons["home.compose"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.compose"].isHittable)
    // The tap opened nothing under it.
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 5))
    XCTContext.runActivity(named: "gone \(Date().timeIntervalSince(began)) s after the launch") { _ in }
  }

  /// The post being read is where it was.
  @MainActor
  func testAStartScreenMovesNothingInHome() throws {
    let app = launch(.inEnglish(), ["-AstrenzaFixturePositions", "fresh"], .light)
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    list.swipeUp(velocity: .slow)
    list.swipeUp(velocity: .slow)
    sleep(2)
    let posts = list.descendants(matching: .staticText).matching(
      NSPredicate(format: "label BEGINSWITH %@", "Synthetic note "))
    let read = try XCTUnwrap(
      posts.allElementsBoundByIndex.first { $0.frame.minY > list.frame.minY + 150 && $0.isHittable })
    let (text, place) = (String(read.label.prefix { $0 != ":" }), read.frame.minY)
    XCUIDevice.shared.press(.home)
    sleep(2)
    app.terminate()
    let again = launch(
      .inEnglish(), ["-AstrenzaFixturePositions", "kept", "-AstrenzaLaunchShow", "moon+land"], .light)
    XCTAssertTrue(again.descendants(matching: .any)["launch.cover"].waitForNonExistence(timeout: 5))
    let restored = again.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    XCTAssertTrue(restored.waitForExistence(timeout: 5))
    XCTAssertEqual(restored.frame.minY, place, accuracy: 1)
    attach(again, "start-over-the-place")
  }

  @MainActor
  private func launch(
    _ app: XCUIApplication, _ arguments: [String], _ appearance: XCUIDevice.Appearance, mode: String = "account",
    size: String? = nil
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", mode] + arguments
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    return app
  }

  @MainActor
  private func open(
    _ app: XCUIApplication, _ show: String, _ appearance: XCUIDevice.Appearance = .light, size: String? = nil,
    chosen: [String] = []
  ) {
    let arguments = [
      "-AstrenzaLaunchShow", show, "-AstrenzaLaunchStands", "2.8", "-AstrenzaLaunchSeconds", "0.23",
      "-AstrenzaLaunchDate", "2026-12-24T12:00:00Z",
    ]
    let app = launch(app, arguments + chosen, appearance, size: size)
    let name = chosen.isEmpty ? show : "\(show)-chosen-look"
    attach(app, "start-\(name)")
    XCTAssertTrue(app.descendants(matching: .any)["launch.cover"].waitForNonExistence(timeout: 5), name)
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 5), name)
    XCTAssertTrue(app.buttons["home.compose"].isHittable, name)
    attach(app, "start-\(name)-home")
  }

  @MainActor
  private func openSlowly(
    _ app: XCUIApplication, _ appearance: XCUIDevice.Appearance, _ name: String, size: String? = nil, says words: String
  ) {
    let app = launch(app, [], appearance, mode: "account-slow", size: size)
    attach(app, "launch-cover-\(name)")
    XCTAssertTrue(app.descendants(matching: .any)["home.opening"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any)["launch.cover"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.compose"].isHittable)
    XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 5))
    attach(app, "launch-home-\(name)")
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any)["home.opening"].waitForNonExistence(timeout: 5))
    attach(app, "launch-posts-\(name)")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
