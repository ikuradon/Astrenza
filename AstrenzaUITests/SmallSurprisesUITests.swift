import XCTest

/// The surprises of a moment and those of the quiet places (docs/spec.md, "Small surprises"), each named by an argument,
/// as nothing in a test hangs on chance. On synthetic accounts, no network.
final class SmallSurprisesUITests: XCTestCase {
  private static let large = "UICTContentSizeCategoryAccessibilityL"

  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func launch(
    _ fixture: String, _ arguments: [String] = [], _ appearance: XCUIDevice.Appearance = .light, size: String? = nil,
    in app: XCUIApplication = .inEnglish()
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", fixture] + arguments
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  /// The heart is filled while it plays, a second tap at once empties it, and the repost goes as it does without one.
  @MainActor
  func testAHeartAndARepostWithAMoment() {
    for (moment, appearance) in [("heart-planet", XCUIDevice.Appearance.light), ("heart-moon", .dark)] {
      let app = launch("account-writer", ["-AstrenzaMoments", "\(moment),repost-moon"], appearance)
      let post = app.cells.containing(NSPredicate(format: "label CONTAINS 'Synthetic note 39'")).firstMatch
      let (heart, repost) = (post.buttons["row.action.react"], post.buttons["row.action.repost"])
      XCTAssertTrue(heart.waitForExistence(timeout: 10))
      let place = heart.frame
      heart.tap()
      attach("\(moment)-now")
      XCTAssertTrue(heart.wait(for: \.isSelected, toEqual: true, timeout: 5))
      sleep(1)
      attach("\(moment)-after")
      heart.tap()
      XCTAssertTrue(heart.wait(for: \.isSelected, toEqual: false, timeout: 5))
      // Two taps in one moment.
      heart.doubleTap()
      sleep(1)
      attach("\(moment)-twice")
      XCTAssertEqual(heart.frame, place)
      repost.tap()
      let confirm = app.buttons.matching(
        NSPredicate(format: "label == 'Repost' AND identifier != 'row.action.repost'")
      ).firstMatch
      XCTAssertTrue(confirm.waitForExistence(timeout: 5))
      confirm.tap()
      XCTAssertTrue(repost.wait(for: \.isSelected, toEqual: true, timeout: 5))
      attach("\(moment)-repost-after")
      app.terminate()
    }
  }

  /// The words stand beside the planet, and alone at a large size.
  @MainActor
  func testThePlanetRisesBesideNothingNew() throws {
    for (name, app, appearance, size, words) in [
      ("en", XCUIApplication.inEnglish(), XCUIDevice.Appearance.light, nil, "Nothing new"),
      ("ja", .inJapanese(), .dark, nil, "新着はありません"),
      ("large", .inJapanese(), .light, Self.large, "新着はありません"),
    ] {
      _ = launch("account-nothing-new", ["-AstrenzaMoments", "line-planet"], appearance, size: size, in: app)
      try PullFinger(app: app).pull(through: [PullFinger.Stop(open: 100, name: "asks")]) { _ in }
      let line = app.staticTexts["list.pullLine"]
      XCTAssertTrue(line.waitForExistence(timeout: 10))
      attach("line-\(name)")
      XCTAssertEqual(line.label, words)
      // The planet's room is at the start of the line, which stands in the middle of the screen.
      XCTAssertEqual(line.frame.midX - app.frame.midX, name == "large" ? 0 : 11, accuracy: 1)
      app.terminate()
    }
  }

  /// Every drawing of a pull with the stars beyond it, out and back, and over a header image.
  @MainActor
  func testStarsLightUpInAPullThatGoesFar() throws {
    let stops = [(98, "1-none"), (117, "2-some"), (136, "3-all"), (108, "4-back"), (136, "5-again")]
      .map { PullFinger.Stop(open: $0.0, name: $0.1) }
    for (index, drawing) in ["orbit", "sunrise", "cells", "sling"].enumerated() {
      let app = launch(
        "account-banners", ["-AstrenzaPullDrawing", drawing], index.isMultiple(of: 2) ? .light : .dark)
      try PullFinger(app: app).pull(through: stops) { attach("stars-\(drawing)-\($0.name)") }
      sleep(6)
      if drawing == "orbit" {
        app.descendants(matching: .any)["timeline.unreadPill"].tap()
        app.buttons.matching(identifier: "row.name").matching(NSPredicate(format: "label CONTAINS 'Example Author 3'"))
          .firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
        try PullFinger(app: app).pull(through: [stops[2]]) { attach("stars-header-\($0.name)") }
      }
      app.terminate()
    }
  }

  /// Below the last row of a profile that has nothing older. It takes no touch: a tap on the row looks again.
  @MainActor
  func testTheEndOfAListHasAFlag() {
    for (name, appearance, size) in [
      ("light", XCUIDevice.Appearance.light, nil), ("dark", .dark, nil), ("large", .light, Self.large),
    ] {
      let app = launch("account", [], appearance, size: size)
      app.buttons.matching(identifier: "row.name").firstMatch.tap()
      XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
      let end = app.buttons["timeline.end"]
      for _ in 0..<12 where !end.isHittable { app.swipeUp() }
      XCTAssertTrue(end.label.hasPrefix("No older posts found"), end.label)
      app.swipeUp()
      sleep(1)
      attach("flag-\(name)")
      app.terminate()
    }
  }

  @MainActor
  func testMessagesWithoutOneHaveAnEnvelopeInARing() {
    for (name, app, appearance, size) in [
      ("en", XCUIApplication.inEnglish(), XCUIDevice.Appearance.light, nil),
      ("ja", .inJapanese(), .dark, nil), ("large", .inEnglish(), .light, Self.large),
    ] {
      _ = launch("account-writer", [], appearance, size: size, in: app)
      app.tabBars.buttons.element(boundBy: 2).tap()
      XCTAssertTrue(app.descendants(matching: .any)["messages.empty"].waitForExistence(timeout: 10))
      attach("envelope-\(name)")
      app.terminate()
    }
  }

  @MainActor
  private func attach(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
