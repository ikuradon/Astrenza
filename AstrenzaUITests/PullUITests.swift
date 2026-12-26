import XCTest

/// What a pull says when it brought nothing (docs/spec.md, "A pull"), in every kind of list of the synthetic account.
/// The fixtures show the line eight times as long. No network.
final class PullUITests: XCTestCase {
  override func setUp() async throws {
    continueAfterFailure = false
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func launch(
    _ fixture: String, size: String? = nil, appearance: XCUIDevice.Appearance = .light,
    in app: XCUIApplication = .inEnglish()
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  /// Pulls down from the upper part of the screen, and returns once the line says `text`.
  @MainActor
  private func pull(_ app: XCUIApplication, says text: String, _ name: String) {
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(
      forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: .fast, thenHoldForDuration: 0)
    let line = app.staticTexts["list.pullLine"]
    XCTAssertTrue(line.waitForExistence(timeout: 10), "\(name) says nothing")
    XCTAssertEqual(line.label, text)
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "pull-\(name)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// The line moves nothing and goes by itself.
  @MainActor
  func testAPullInHomeSaysThatNothingIsNew() {
    let app = launch("account-nothing-new")
    let first = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Synthetic note 39'"))
      .firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    let place = first.frame.minY
    pull(app, says: "Nothing new", "home")
    XCTAssertEqual(first.frame.minY, place, accuracy: 1, "the line moved the list")
    XCTAssertTrue(app.staticTexts["list.pullLine"].waitForNonExistence(timeout: 15))
  }

  @MainActor
  func testAPullWithoutANetworkSaysSo() {
    for (appearance, size, name) in [
      (XCUIDevice.Appearance.light, nil, "offline"),
      (.dark, "UICTContentSizeCategoryAccessibilityXXXL", "offline-dark-large"),
    ] {
      let app = launch("account-offline", size: size, appearance: appearance)
      pull(app, says: "No network", name)
    }
  }

  @MainActor
  func testTheLineSpeaksJapanese() {
    pull(launch("account-nothing-new", in: .inJapanese()), says: "新着はありません", "ja-home")
    pull(launch("account-offline", in: .inJapanese()), says: "オフラインです", "ja-offline")
  }

  @MainActor
  func testEveryOtherListSaysIt() {
    let app = launch("account-writer-messages")
    app.tabBars.buttons["Mentions"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["row.activity.author"].firstMatch.waitForExistence(timeout: 10))
    pull(app, says: "Nothing new", "mentions")

    app.descendants(matching: .any)["row.activity.author"].firstMatch.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 5))
    pull(app, says: "Nothing new", "profile")
    app.navigationBars.buttons.firstMatch.tap()

    app.descendants(matching: .any)["row.activity.post"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Post"].waitForExistence(timeout: 5))
    pull(app, says: "Nothing new", "post")

    app.tabBars.buttons["Messages"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["messages.conversation"].firstMatch.waitForExistence(timeout: 10))
    // The fixture's friend writes in the first seconds.
    sleep(4)
    pull(app, says: "Nothing new", "messages")

    app.tabBars.buttons["Search"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("walk\n")
    let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'found on a relay'"))
    XCTAssertTrue(found.firstMatch.waitForExistence(timeout: 10))
    pull(app, says: "Nothing new", "search")
  }
}
