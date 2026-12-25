import XCTest

/// How a post looks in a list (docs/spec.md, "A post in a list") on a synthetic account that writes, beside a second
/// one that does, with posts of every sort (`FixtureTimeline.rows`). No network.
final class PostRowsUITests: XCTestCase {
  private static let new = "Rows: a new post."
  private static let elsewhere = "Rows: a post by somebody with long names."
  private static let own = "Rows: a post of the account's own."
  private static let sorts = [
    new, elsewhere, "Rows: a post by nobody known.", "Rows: a post without zaps.", own,
    "Post by Haru that Sora reposted.",
  ]

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(size: String? = nil, _ appearance: XCUIDevice.Appearance = .light) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-rows"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    XCUIDevice.shared.appearance = appearance
    addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    app.launch()
    XCTAssertTrue(row(app, Self.new).waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  private func scroll(_ app: XCUIApplication, to text: String) -> XCUIElement {
    let row = row(app, text)
    let bottom = app.tabBars.firstMatch.frame.minY - 80
    for _ in 0..<12 where !row.exists || row.buttons["row.action.more"].frame.maxY > bottom {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
      start.press(
        forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -180)), withVelocity: .slow,
        thenHoldForDuration: 0.1)
    }
    XCTAssertTrue(row.exists, text)
    return row
  }

  /// Whoever wrote it, whoever reposted it, zapped or not, in the list and in the detail, in every text size: only the
  /// zap may be missing, and its place stays.
  @MainActor
  func testEveryPostHasItsButtonsAtTheSamePlaces() {
    for name in ["light", "dark", "XL"] {
      let app = launch(
        size: name == "XL" ? "UICTContentSizeCategoryAccessibilityXL" : nil, name == "dark" ? .dark : .light)
      says(row(app, Self.new), "haru@example.com, The address points to this account")
      says(row(app, Self.elsewhere), "The address does not point to this account")
      attach(app, "rows-\(name)")
      var places: [String: CGFloat] = [:]
      for sort in Self.sorts {
        let row = scroll(app, to: sort)
        let zaps = [Self.new, Self.elsewhere, "Post by Haru that Sora reposted."].contains(sort)
        check(row, zaps: zaps, against: &places, "\(sort), \(name)")
      }
      attach(app, "rows-\(name)-below")
      app.staticTexts[Self.sorts[5]].firstMatch.tap()
      let opened = app.descendants(matching: .any)["post.opened"]
      XCTAssertTrue(opened.waitForExistence(timeout: 10))
      check(opened, zaps: true, against: &places, "the opened post, \(name)", inset: true)
      attach(app, "rows-\(name)-detail")
      app.terminate()
    }
  }

  /// The name lines' button reads them out.
  @MainActor
  private func says(_ post: XCUIElement, _ text: String) {
    let name = post.buttons["row.name"]
    let said = expectation(for: NSPredicate(format: "label CONTAINS %@", text), evaluatedWith: name)
    XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 10), .completed, name.label)
  }

  /// `inset`: the opened post's buttons begin at its own left edge, not beside an avatar.
  @MainActor
  private func check(
    _ post: XCUIElement, zaps: Bool, against places: inout [String: CGFloat], _ what: String, inset: Bool = false
  ) {
    XCTAssertEqual(post.buttons["row.action.zap"].exists, zaps, what)
    var found: [CGFloat] = []
    for button in ["reply", "repost", "react", "zap", "share", "more"] where button != "zap" || zaps {
      let element = post.buttons["row.action.\(button)"]
      XCTAssertTrue(element.exists, "\(what): \(button)")
      found.append(element.frame.midX)
      if inset { continue }
      XCTAssertEqual(element.frame.midX, places[button] ?? element.frame.midX, accuracy: 0.5, "\(what): \(button)")
      places[button] = element.frame.midX
    }
    if zaps {
      let step = found[1] - found[0]
      for (left, right) in zip(found, found.dropFirst()) { XCTAssertEqual(right - left, step, accuracy: 1, what) }
    }
  }

  /// The same menu for everybody's posts, deleting and muting apart.
  @MainActor
  func testTheMenuButtonOpensAMenuOnEveryPost() {
    let app = launch()
    row(app, Self.new).buttons["row.action.more"].tap()
    let mute = app.buttons["Mute @Haru Example"]
    XCTAssertTrue(mute.waitForExistence(timeout: 5))
    for entry in ["Copy address", "Open in browser", "View details"] { XCTAssertTrue(app.buttons[entry].exists, entry) }
    XCTAssertFalse(app.buttons["Delete post"].exists)
    attach(app, "menu-theirs")
    app.buttons["View details"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()

    scroll(app, to: Self.own).buttons["row.action.more"].tap()
    XCTAssertTrue(app.buttons["Delete post"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Copy address"].exists)
    attach(app, "menu-own")
  }

  /// Each button's long press offers what belongs to it, another account's reaction among it.
  @MainActor
  func testALongPressOnAButtonIsAboutThatButton() {
    let app = launch()
    let post = row(app, Self.new)
    let heart = post.buttons["row.action.react"]
    heart.press(forDuration: 1)
    let other = app.buttons["React from Second Example"]
    XCTAssertTrue(other.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Copy text"].exists, "it is the whole post's menu")
    attach(app, "press-react")
    other.tap()
    XCTAssertTrue(other.waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
    XCTAssertFalse(heart.isSelected, "the reaction is the shown account's")

    let party = app.buttons.matching(NSPredicate(format: "identifier == 'emoji.choice' AND label == '🎉'")).firstMatch
    for isGiven in [false, true] {
      heart.press(forDuration: 1)
      app.buttons["Choose an emoji"].tap()
      XCTAssertTrue(party.waitForExistence(timeout: 5))
      XCTAssertEqual(party.isSelected, isGiven, "the sheet marks what was reacted with")
      attach(app, "press-emoji-\(isGiven)")
      if isGiven { app.buttons["emoji.close"].tap() } else { party.tap() }
      XCTAssertTrue(party.waitForNonExistence(timeout: 5))
    }
    XCTAssertFalse(heart.isSelected, "another emoji filled the heart")

    post.buttons["row.action.zap"].press(forDuration: 1)
    XCTAssertTrue(app.buttons["1,000 sats"].waitForExistence(timeout: 5))
    attach(app, "press-zap")
    app.buttons["1,000 sats"].tap()
    let send = app.buttons["zap.send"]
    XCTAssertTrue(send.waitForExistence(timeout: 10))
    XCTAssertTrue(send.label.contains("1,000 sats"), send.label)
    app.buttons["zap.close"].tap()
    XCTAssertTrue(send.waitForNonExistence(timeout: 5))

    post.buttons["row.action.reply"].press(forDuration: 1)
    app.buttons["Reply from Second Example"].tap()
    XCTAssertTrue(app.navigationBars["Reply from Second Example"].waitForExistence(timeout: 5))
    attach(app, "reply-from-another")
  }

  /// An age counts on by itself; the settings show the date and the time instead, and nothing moves for either.
  @MainActor
  func testAgesCountOnAndCanBeDates() {
    let app = launch()
    let post = row(app, Self.new)
    let height = post.frame.height
    let name = post.buttons["row.name"]
    let first = name.label
    XCTAssertTrue(first.contains("second"), first)
    let moved = expectation(for: NSPredicate(format: "label != %@", first), evaluatedWith: name)
    XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 5), .completed, "the age stands still")
    app.openSettings()
    let choice = app.buttons["settings.dateFormat"]
    for _ in 0..<8 where !choice.exists || !choice.isHittable { app.swipeUp(velocity: .slow) }
    choice.tap()
    app.buttons["Absolute"].tap()
    attach(app, "settings-date-format")
    app.closeSettings()
    XCTAssertTrue(name.label.contains(":"), name.label)
    XCTAssertEqual(post.frame.height, height)
    attach(app, "rows-absolute")
  }

  /// One button, at one place, wherever posts are listed.
  @MainActor
  func testTheComposeButtonStandsAtTheSamePlaceEverywhere() {
    let app = launch()
    let home = app.buttons["home.compose"]
    XCTAssertTrue(home.exists)
    let place = home.frame
    let other = app.buttons["list.compose"]
    row(app, Self.new).buttons["row.name"].tap()
    XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(other.waitForExistence(timeout: 5))
    XCTAssertEqual(other.frame, place, "on a profile")
    attach(app, "compose-profile")
    app.tabBars.buttons["Mentions"].tap()
    XCTAssertTrue(other.waitForExistence(timeout: 5))
    XCTAssertEqual(other.frame, place, "on Mentions")
    attach(app, "compose-mentions")
    other.tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.text"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
