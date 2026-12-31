import XCTest

/// The cards and menus of a long press (docs/spec.md, "Long press") on the synthetic accounts. No network.
final class LongPressUITests: XCTestCase {
  private static let post = "Rows: a new post."

  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testAPictureShowsWhoItIsAndWhatCanBeDone() {
    for look in ["light", "dark", "XL"] {
      let app = launch(
        "account-writer-rows", size: look == "XL" ? "UICTContentSizeCategoryAccessibilityXL" : nil,
        appearance: look == "dark" ? .dark : .light)
      avatar(app).press(forDuration: 1.2)
      for entry in ["Mention", "Mute @Haru Example", "Add to a list", "Open profile", "Share"] {
        XCTAssertTrue(app.buttons[entry].waitForExistence(timeout: 5), "no \(entry), \(look)")
      }
      sleep(1)
      attach(app, "press-person-\(look)")
      app.terminate()
    }
  }

  @MainActor
  func testTheMenuOfAPictureWorks() {
    let app = launch("account-writer-rows")
    avatar(app).press(forDuration: 1.2)
    let (follow, unfollow) = (app.buttons["Follow"], app.buttons["Unfollow"])
    XCTAssertTrue(follow.waitForExistence(timeout: 5))
    follow.tap()
    XCTAssertTrue(follow.waitForNonExistence(timeout: 5))
    // The relays are asked for the newest list first.
    sleep(1)
    avatar(app).press(forDuration: 1.2)
    XCTAssertTrue(unfollow.waitForExistence(timeout: 5))
    unfollow.tap()
    let question = app.alerts["Unfollow @Haru Example?"]
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    attach(app, "press-unfollow")
    question.buttons["Cancel"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 5))

    avatar(app).press(forDuration: 1.2)
    app.buttons["Mute @Haru Example"].tap()
    XCTAssertTrue(app.buttons["For 6 hours"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "press-mute-times")
    app.buttons["For 6 hours"].tap()
    XCTAssertTrue(app.buttons["For 6 hours"].waitForNonExistence(timeout: 5))
    avatar(app).press(forDuration: 1.2)
    XCTAssertTrue(app.buttons["Pause the mute"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "press-muted")
    // The pictures in the list have the same name; the menu comes first.
    app.buttons["Open profile"].firstMatch.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
  }

  /// The post's detail was open, so its reactions are on the phone.
  @MainActor
  func testTheHeartShowsWhoReacted() {
    let app = launch("account-writer-reactions")
    let quoted = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'A reposted fixture note'")).firstMatch
    let list = app.descendants(matching: .any)["timeline.list"]
    for _ in 0..<20 where !(quoted.exists && quoted.isHittable) { list.swipeUp(velocity: .slow) }
    quoted.tap()
    let detail = app.descendants(matching: .any)["post.detail"]
    XCTAssertTrue(detail.waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 5))
    let opened = app.descendants(matching: .any)["post.opened"].firstMatch
    let quotes = app.buttons["post.quotes"]
    XCTAssertTrue(quotes.waitForExistence(timeout: 10))
    for (button, entry) in [("react", "View reactions"), ("repost", "View quotes")] {
      opened.buttons["row.action.\(button)"].press(forDuration: 1.2)
      XCTAssertTrue(app.buttons[entry].waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "press-\(button)")
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
      XCTAssertTrue(app.buttons[entry].waitForNonExistence(timeout: 5))
    }
  }

  @MainActor
  func testALinkCardLiftsOffWithItsMenu() {
    let app = launch("account-writer")
    let link = app.buttons["row.link"].firstMatch
    let list = app.descendants(matching: .any)["timeline.list"]
    for _ in 0..<20 where !(link.exists && link.isHittable) { list.swipeUp(velocity: .slow) }
    link.press(forDuration: 1.2)
    for entry in ["Open link", "Open link in browser", "Copy link", "Share"] {
      XCTAssertTrue(app.buttons[entry].waitForExistence(timeout: 5), entry)
    }
    sleep(1)
    attach(app, "press-link")
  }

  /// A list SwiftUI draws has one menu for a row: the whole post's, on whatever the finger rests. The other account of the
  /// device answers from there too.
  @MainActor
  func testAPostOfTheSearchHasItsWholeMenuEverywhere() {
    let app = launch("account-writer-rows")
    let post = search(app, "Search")
    for place in ["row.avatar", "row.action.react"] {
      post.buttons[place].press(forDuration: 1.2)
      XCTAssertTrue(app.buttons["Copy text"].waitForExistence(timeout: 5), place)
      sleep(1)
      attach(app, "press-search-\(place)")
      // Below the bar with the time, which takes a tap for itself.
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
      XCTAssertTrue(app.buttons["Copy text"].waitForNonExistence(timeout: 5))
    }
    post.buttons["row.action.reply"].press(forDuration: 1.2)
    app.buttons["From another account"].tap()
    let reply = app.buttons["Reply from Second Example"]
    XCTAssertTrue(reply.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Repost from Second Example"].exists && app.buttons["React from Second Example"].exists)
    sleep(1)
    attach(app, "press-search-others")
    reply.tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.text"].waitForExistence(timeout: 10))
    attach(app, "press-search-others-reply")
  }

  @MainActor
  func testTheMenuOfTheSearchInJapanese() {
    let app = launch("account-writer-rows", japanese: true)
    search(app, "検索").buttons["row.action.reply"].press(forDuration: 1.2)
    let others = app.buttons["別のアカウントを使う"]
    XCTAssertTrue(others.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "press-search-japanese")
    others.tap()
    XCTAssertTrue(app.buttons["Second Exampleとして返信"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "press-search-others-japanese")
  }

  @MainActor
  func testTheCardInJapanese() {
    let app = launch("account-writer-rows", japanese: true)
    avatar(app).press(forDuration: 1.2)
    let mute = app.buttons["@Haru Exampleをミュート"]
    XCTAssertTrue(mute.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "press-person-japanese")
    mute.tap()
    XCTAssertTrue(app.buttons["6時間"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "press-mute-japanese")
  }

  // MARK: Steps

  @MainActor
  private func launch(
    _ account: String, size: String? = nil, appearance: XCUIDevice.Appearance = .light, japanese: Bool = false
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = japanese ? XCUIApplication.inJapanese() : .inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", account]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 20))
    return app
  }

  /// The first post the search finds.
  @MainActor
  private func search(_ app: XCUIApplication, _ tab: String) -> XCUIElement {
    app.tabBars.buttons[tab].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("new post")
    let post = app.descendants(matching: .any)["search.post"].firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 10))
    return post
  }

  /// Haru's.
  @MainActor
  private func avatar(_ app: XCUIApplication) -> XCUIElement {
    let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", Self.post)).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    return row.buttons["row.avatar"].firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
