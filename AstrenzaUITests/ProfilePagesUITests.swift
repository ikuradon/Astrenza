import XCTest

/// What a profile tells and leads to (docs/spec.md, "Profile"), on the synthetic account. No network.
final class ProfilePagesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func launch(
    _ app: XCUIApplication = .inEnglish(), size: String? = nil, appearance: XCUIDevice.Appearance = .light
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-people"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"] }
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 20))
    return app
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor
  private func openTheGardener(_ app: XCUIApplication) {
    let name = app.buttons.matching(identifier: "row.name").matching(NSPredicate(format: "label CONTAINS 'Mara'"))
      .firstMatch
    XCTAssertTrue(name.waitForExistence(timeout: 10))
    name.tap()
    XCTAssertTrue(app.buttons["profile.following"].waitForExistence(timeout: 10))
    sleep(1)
  }

  @MainActor
  func testABiographyAndItsFactsLeadOn() {
    let app = launch()
    openTheGardener(app)
    XCTAssertTrue(app.staticTexts["profile.followsYou"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons["profile.website"].label, "garden.example.com")
    XCTAssertTrue(app.buttons["profile.lightning"].waitForExistence(timeout: 5))
    attach(app, "people-profile")
    app.buttons["profile.menu"].tap()
    XCTAssertTrue(app.buttons["Copy npub"].waitForExistence(timeout: 5))
    attach(app, "people-profile-menu")
    app.closeMenu(with: "Copy npub")

    let back = app.navigationBars.buttons.firstMatch
    app.links["@Example Author 5"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Example Author 5"].firstMatch.waitForExistence(timeout: 10))
    back.tap()
    XCTAssertTrue(app.buttons["profile.website"].waitForExistence(timeout: 5))
    app.links.matching(NSPredicate(format: "label BEGINSWITH 'note1'")).firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Post"].waitForExistence(timeout: 10))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["profile.website"].waitForExistence(timeout: 5))
    app.buttons["profile.website"].tap()
    app.closePage()
    app.buttons["profile.lightning"].tap()
    XCTAssertTrue(app.buttons["zap.close"].waitForExistence(timeout: 5))
  }

  @MainActor
  func testThePeopleSomebodyFollowsAreAListWithFollowOnEach() {
    let app = launch()
    openTheGardener(app)
    app.buttons["profile.following"].tap()
    let person = app.buttons["followed.person"].firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 10))
    sleep(1)
    attach(app, "people-followed")
    // The newest is the account itself, which nobody follows from here.
    let follow = app.buttons["profile.follow"].firstMatch
    XCTAssertEqual(follow.label, "Follow")
    follow.tap()
    XCTAssertTrue(follow.wait(for: \.label, toEqual: "Following", timeout: 5))
    attach(app, "people-followed-one")
    app.buttons.matching(identifier: "followed.person").element(boundBy: 1).tap()
    XCTAssertTrue(app.buttons["profile.menu"].waitForExistence(timeout: 10))
  }

  @MainActor
  func testAProfileInTheDarkAtALargeTextSize() {
    let app = launch(size: "AccessibilityL", appearance: .dark)
    openTheGardener(app)
    attach(app, "people-profile-dark-large")
    let following = app.buttons["profile.following"]
    for _ in 0..<4 where !following.isHittable { app.swipeUp(velocity: .slow) }
    attach(app, "people-profile-dark-large-below")
    following.tap()
    XCTAssertTrue(app.buttons["followed.person"].firstMatch.waitForExistence(timeout: 10))
    attach(app, "people-followed-dark-large")
  }

  @MainActor
  func testAProfileInJapanese() {
    let app = launch(.inJapanese())
    openTheGardener(app)
    attach(app, "people-profile-ja")
    app.buttons["profile.menu"].tap()
    XCTAssertTrue(app.buttons["npubをコピー"].waitForExistence(timeout: 5))
    attach(app, "people-profile-menu-ja")
  }

  /// A post is bookmarked from its menu, and stands first among the bookmarks on the account's own profile.
  @MainActor
  func testBookmarksAndReactionsAreOnTheOwnProfile() {
    let app = launch()
    let more = app.buttons.matching(identifier: "row.action.more").firstMatch
    XCTAssertTrue(more.waitForExistence(timeout: 10))
    more.tap()
    let bookmark = app.buttons["Bookmark"]
    XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "people-menu-bookmark")
    bookmark.tap()
    XCTAssertTrue(bookmark.waitForNonExistence(timeout: 5))
    app.buttons.matching(identifier: "row.action.react").firstMatch.press(forDuration: 1.2)
    let remove = app.buttons["Remove bookmark"]
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "people-heart-bookmark")
    app.closeMenu(with: "Remove bookmark")

    open("profile.bookmarks", in: app)
    let first = app.descendants(matching: .any).matching(identifier: "bookmarks.post").firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    let newest = NSPredicate(format: "label CONTAINS 'tulips are out' OR value CONTAINS 'tulips are out'")
    XCTAssertTrue(first.descendants(matching: .any).matching(newest).firstMatch.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "people-bookmarks")
    for _ in 0..<4 { app.swipeUp() }
    attach(app, "people-bookmarks-end")
    app.navigationBars.buttons.firstMatch.tap()
    let reactions = app.buttons["profile.reactions"]
    XCTAssertTrue(reactions.waitForExistence(timeout: 5))
    reactions.tap()
    XCTAssertTrue(
      app.descendants(matching: .any).matching(identifier: "reactions.post").firstMatch.waitForExistence(timeout: 10))
    sleep(1)
    attach(app, "people-reactions")
  }

  /// The same search from a profile's menu and from Home's title: only that list's posts, and relays on the search key.
  @MainActor
  func testOnesPostsAndTheTimelineAreSearchedAlone() {
    let app = launch()
    openTheGardener(app)
    search("profile.menu", "profile.search", for: "tulips", in: app, as: "people-search-person")
    XCTAssertTrue(app.navigationBars["Posts by Mara of the Garden"].waitForExistence(timeout: 5))
    // The key, as a typed return leaves the Kana keyboard standing; a keyboard below the screen has none.
    let key = app.keyboards.buttons["Search"]
    if key.waitForExistence(timeout: 5), key.isHittable { key.tap() } else { app.typeText("\n") }
    XCTAssertTrue(app.descendants(matching: .any)["search.answered"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "people-search-person-relays")
    for _ in 0..<2 { app.navigationBars.buttons.firstMatch.tap() }

    search("home.timeline", "timelines.search", for: "tulips", in: app, as: "people-search-home")
    XCTAssertTrue(app.navigationBars["Posts in Home"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.descendants(matching: .any)["search.destination"].label.contains("relay.example.com"))
  }

  @MainActor
  func testTheSearchOfAListInTheDarkAtALargeTextSizeAndInJapanese() {
    for look in ["large", "ja"] {
      let app =
        look == "ja" ? launch(.inJapanese()) : launch(size: "AccessibilityL", appearance: .dark)
      search("home.timeline", "timelines.search", for: "fixture", in: app, as: "people-search-home-\(look)")
      app.terminate()
    }
  }

  /// Opens the search of a list from its menu and types, without a tap on the field.
  @MainActor
  private func search(_ menu: String, _ entry: String, for words: String, in app: XCUIApplication, as name: String) {
    app.buttons[menu].tap()
    app.reachInMenu(entry)
    sleep(1)
    attach(app, "\(name)-menu")
    app.buttons[entry].tap()
    XCTAssertTrue(app.textFields["search.field"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the field takes no typing by itself")
    attach(app, "\(name)-empty")
    app.typeText(words)
    let post = app.descendants(matching: .any).matching(identifier: "search.post").firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 10))
    sleep(1)
    attach(app, name)
  }

  @MainActor
  func testBookmarksInTheDarkAtALargeTextSizeAndInJapanese() {
    for look in ["large", "ja"] {
      let app =
        look == "ja" ? launch(.inJapanese()) : launch(size: "AccessibilityL", appearance: .dark)
      open("profile.bookmarks", in: app, as: "people-own-profile-\(look)")
      let first = app.descendants(matching: .any).matching(identifier: "bookmarks.post").firstMatch
      XCTAssertTrue(first.waitForExistence(timeout: 10))
      sleep(1)
      attach(app, "people-bookmarks-\(look)")
      for _ in 0..<(look == "ja" ? 4 : 9) { app.swipeUp() }
      attach(app, "people-bookmarks-end-\(look)")
      app.terminate()
    }
  }

  /// A list on the account's own profile, its last tab.
  @MainActor
  private func open(_ entry: String, in app: XCUIApplication, as name: String = "people-own-profile") {
    app.tabBars.buttons.element(boundBy: 4).tap()
    let button = app.buttons[entry]
    XCTAssertTrue(button.waitForExistence(timeout: 10))
    sleep(1)
    attach(app, name)
    for _ in 0..<4 where !button.isHittable { app.swipeUp(velocity: .slow) }
    button.tap()
  }
}
