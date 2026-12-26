import XCTest

/// The spacing, the picture size and the text size chosen under "Display" (docs/spec.md) on every screen with posts, on
/// the synthetic account that knows people with banners. No network.
final class RowLookUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// "Both count in every list."
  @MainActor
  func testCompactHoldsInAProfileAnOpenedPostAndMentions() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-banners"]
    app.launch()
    XCTAssertTrue(app.buttons["row.name"].firstMatch.waitForExistence(timeout: 10))
    let normal = heights(app, named: "normal")
    app.openSettings("display")
    app.pick("Compact", of: "settings.density")
    app.closeSettings()
    let compact = heights(app, named: "compact")
    for (place, height) in normal { XCTAssertLessThan(compact[place] ?? height, height - 5, place) }

    // At the smallest text iOS has nothing of a profile's top is lost.
    app.openSettings("display")
    app.turn("settings.followsTextSize")
    let slider = app.sliders["settings.textSize"]
    XCTAssertTrue(slider.waitForExistence(timeout: 5))
    slider.adjust(toNormalizedSliderPosition: 0)
    XCTAssertEqual(slider.value as? String, "Step 1 of 12")
    app.closeSettings()
    _ = heights(app, named: "smallest")
  }

  /// Half of the text's width, at its left edge, in the roomy rows and in the compact ones.
  @MainActor
  func testSmallPicturesStandAtTheTextsLeftEdge() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    app.launch()
    let picture = app.buttons["row.media"].firstMatch
    XCTAssertTrue(app.buttons["row.name"].firstMatch.waitForExistence(timeout: 10))
    let compose = app.buttons["home.compose"].frame.minY
    for _ in 0..<8 where !(picture.exists && picture.frame.maxY < compose) { app.swipeUp(velocity: .slow) }
    let large = picture.frame
    for spacing in ["Roomy", "Compact"] {
      app.openSettings("display")
      app.pick(spacing, of: "settings.density")
      if spacing == "Roomy" { app.pick("Small", of: "settings.pictureSize") }
      app.closeSettings()
      XCTAssertEqual(picture.frame.width, large.width / 2, accuracy: 2, spacing)
      XCTAssertEqual(picture.frame.minX, large.minX, accuracy: 1, spacing)
      attach("look-\(spacing.lowercased())-small-pictures")
    }
  }

  /// How high a post is on each of the screens, and a picture of each. Ends on Home.
  @MainActor
  private func heights(_ app: XCUIApplication, named name: String) -> [String: CGFloat] {
    var heights: [String: CGFloat] = [:]
    let person = app.buttons.matching(identifier: "row.name")
      .matching(NSPredicate(format: "label CONTAINS 'Example Author 2'")).firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    person.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
    sleep(1)
    attach("look-\(name)-profile")
    // The finger rests before it is lifted, so the list stays where it left it.
    let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.75))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -260)), withVelocity: .slow,
      thenHoldForDuration: 0.5)
    attach("look-\(name)-profile-in-the-bar")
    let post = app.cells.containing(NSPredicate(format: "label CONTAINS 'A post by somebody with a banner.'"))
      .firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    heights["profile"] = post.frame.height

    post.buttons.matching(NSPredicate(format: "label BEGINSWITH 'A post by somebody with a banner.'")).firstMatch.tap()
    let opened = app.descendants(matching: .any)["post.opened"]
    XCTAssertTrue(opened.waitForExistence(timeout: 10), "no post opened")
    sleep(1)
    heights["opened post"] = app.cells.containing(.any, identifier: "post.opened").firstMatch.frame.height
    attach("look-\(name)-opened-post")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(opened.waitForNonExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()

    app.tabBars.buttons["Mentions"].tap()
    let reply = app.cells.containing(NSPredicate(format: "label CONTAINS 'A synthetic reply to the account.'"))
      .firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 5))
    heights["Mentions"] = reply.frame.height
    heights["a reaction"] =
      app.cells.containing(.any, identifier: "row.activity.author").firstMatch.frame.height
    attach("look-\(name)-mentions")
    app.tabBars.buttons["Home"].tap()
    XCTAssertTrue(app.buttons["home.accounts"].waitForExistence(timeout: 5))
    return heights
  }

  @MainActor
  private func attach(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
