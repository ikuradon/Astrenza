import XCTest

/// What the menus of a post open and do (docs/spec.md, "A post in a list"): its quotes, who reacted, reposted and zapped,
/// hiding it, and pinning one's own. On the synthetic accounts. No network; synthetic posts and people only.
final class PostListsUITests: XCTestCase {
  private static let note = "Synthetic note 39"
  private static let own = "A synthetic post of the account's own."
  private static let reposted = "A reposted fixture note"

  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testTheListsOfAPostOpenFromItsButtons() {
    let app = launch("account-writer-reactions")
    let post = bring(app, Self.reposted)
    menu(app, of: post.buttons["row.action.repost"], with: "View reposts", name: "lists-repost-menu")
    app.buttons["View quotes"].tap()
    XCTAssertTrue(app.navigationBars["Quotes"].waitForExistence(timeout: 5))
    let quotes = app.descendants(matching: .any).matching(identifier: "quotes.post")
    XCTAssertTrue(quotes.element(boundBy: 1).waitForExistence(timeout: 5), "not both quotes")
    // The fixture's first question for this post stays unanswered: a tap asks again.
    let end = app.buttons["timeline.end"]
    XCTAssertTrue(end.staticTexts["Some relays did not answer"].exists || end.label.contains("Some relays did not"))
    attach(app, "lists-quotes")
    end.tap()
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'No older posts found'")).firstMatch
        .waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()

    menu(app, of: post.buttons["row.action.react"], with: "View reactions", name: "lists-heart-menu")
    app.buttons["View reactions"].tap()
    let person = app.buttons["people.person"].firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    attach(app, "lists-reactions")
    app.buttons["people.close"].tap()
    XCTAssertTrue(person.waitForNonExistence(timeout: 5))

    post.buttons["row.action.more"].tap()
    XCTAssertTrue(app.buttons["View reposts"].waitForExistence(timeout: 5))
    attach(app, "lists-more-menu")
    app.buttons["View reposts"].tap()
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    attach(app, "lists-reposts")
    // Somebody in it opens on the same tab.
    person.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
    app.navigationBars.buttons.firstMatch.tap()
  }

  /// The number under the opened post leads to the same list, and one of the quotes opens its own detail.
  @MainActor
  func testTheNumberOfQuotesOpensThem() {
    let app = launch("account-writer-reactions")
    openReposted(app)
    let chip = app.buttons["post.quotes"]
    XCTAssertEqual(chip.label, "Quoted in 2 posts")
    attach(app, "quotes-chip")
    chip.tap()
    XCTAssertTrue(app.navigationBars["Quotes"].waitForExistence(timeout: 5))
    app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'by an older client'")).firstMatch.tap()
    XCTAssertTrue(app.descendants(matching: .any)["post.detail"].waitForExistence(timeout: 5))
  }

  @MainActor
  func testTheListsInTheDarkWithLargeText() {
    let app = launch(
      "account-writer-reactions", size: "UICTContentSizeCategoryAccessibilityL", appearance: .dark)
    openReposted(app)
    attach(app, "quotes-chip-large")
    app.buttons["post.quotes"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["quotes.post"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "lists-quotes-large")
  }

  /// Nobody zapped the newest note: the list says so.
  @MainActor
  func testAListWithNobodySaysSo() {
    let app = launch("account")
    let post = bring(app, Self.note)
    menu(app, of: post.buttons["row.action.zap"], with: "View zaps", name: "lists-zap-menu")
    app.buttons["View zaps"].tap()
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "identifier == 'people.none' AND label CONTAINS 'No zaps found'")
      ).firstMatch.waitForExistence(timeout: 5))
    attach(app, "lists-nobody")
  }

  /// The post goes at once, and the settings bring it back.
  @MainActor
  func testAPostIsHiddenAndShownAgain() {
    let app = launch("account")
    let post = bring(app, Self.note)
    post.buttons["row.action.more"].tap()
    XCTAssertTrue(app.buttons["Hide post"].waitForExistence(timeout: 5))
    attach(app, "hide-menu")
    app.buttons["Hide post"].tap()
    XCTAssertTrue(post.waitForNonExistence(timeout: 5), "the hidden post stays")
    attach(app, "hide-done")
    app.openSettings("mutes")
    let hidden = app.descendants(matching: .any).matching(identifier: "mutes.hidden").firstMatch
    XCTAssertTrue(hidden.waitForExistence(timeout: 5))
    XCTAssertTrue(hidden.label.contains(Self.note), hidden.label)
    attach(app, "hide-settings")
    app.buttons["mutes.showAgain"].firstMatch.tap()
    XCTAssertTrue(hidden.waitForNonExistence(timeout: 5))
  }

  @MainActor
  func testAnOwnPostIsPinnedToTheProfile() {
    let app = launch("account-writer")
    let post = bring(app, Self.own)
    post.buttons["row.action.more"].tap()
    XCTAssertTrue(app.buttons["Pin to profile"].waitForExistence(timeout: 5))
    attach(app, "pin-menu")
    app.buttons["Pin to profile"].tap()
    app.tabBars.buttons["Profile"].tap()
    let pinned = app.descendants(matching: .any)["row.pinned"].firstMatch
    XCTAssertTrue(pinned.waitForExistence(timeout: 10), "the pinned post does not show")
    attach(app, "pin-profile")
    app.buttons["row.action.more"].firstMatch.tap()
    app.buttons["Unpin"].tap()
    XCTAssertTrue(pinned.waitForNonExistence(timeout: 10), "it is pinned still")
  }

  /// No relay takes the list: the profile shows the pin, and says so.
  @MainActor
  func testAPinNoRelayTookSaysSo() {
    let app = launch("account-writer-refused")
    let post = bring(app, Self.own)
    post.buttons["row.notSent.retry"].tap()
    let more = post.buttons["row.action.more"]
    XCTAssertTrue(more.waitForExistence(timeout: 5))
    more.tap()
    app.buttons["Pin to profile"].tap()
    app.tabBars.buttons["Profile"].tap()
    let said = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'No relay took your pinned posts'")
    ).firstMatch
    XCTAssertTrue(said.waitForExistence(timeout: 10))
    attach(app, "pin-refused")
  }

  @MainActor
  func testTheMenusAndTheListsInJapanese() {
    let app = launch("account-writer-reactions", japanese: true)
    let post = bring(app, Self.reposted)
    menu(app, of: post.buttons["row.action.repost"], with: "引用を表示", name: "japanese-repost-menu")
    app.buttons["引用を表示"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["quotes.post"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "japanese-quotes")
    app.navigationBars.buttons.firstMatch.tap()
    post.buttons["row.action.more"].tap()
    XCTAssertTrue(app.buttons["投稿を非表示"].waitForExistence(timeout: 5))
    attach(app, "japanese-more-menu")
    app.buttons["投稿を非表示"].tap()
    XCTAssertTrue(post.waitForNonExistence(timeout: 5))
    app.openSettings("mutes")
    XCTAssertTrue(app.buttons["mutes.showAgain"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "japanese-hidden")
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

  /// Scrolls until the post with this text, and what is under it, lies between the bars.
  @MainActor
  private func bring(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    let list = app.descendants(matching: .any)["timeline.list"]
    let bottom = app.buttons["home.compose"].frame.minY - 10
    for _ in 0..<20 where !(row.exists && row.frame.maxY < bottom) {
      list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7)).press(
        forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    XCTAssertTrue(row.waitForExistence(timeout: 5), "no post with \(text)")
    return row
  }

  /// Opens the note that others quoted from the quote of it in Home, down to its chips.
  @MainActor
  private func openReposted(_ app: XCUIApplication) {
    _ = bring(app, Self.reposted)
    app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", Self.reposted)).firstMatch.tap()
    let detail = app.descendants(matching: .any)["post.detail"]
    XCTAssertTrue(detail.waitForExistence(timeout: 10), "no post opened")
    let chip = app.buttons["post.quotes"]
    for _ in 0..<8 where !(chip.exists && chip.isHittable) { detail.swipeUp(velocity: .slow) }
    XCTAssertTrue(chip.isHittable, "no number of quotes")
  }

  /// Presses a button long until its menu shows.
  @MainActor
  private func menu(_ app: XCUIApplication, of button: XCUIElement, with entry: String, name: String) {
    button.press(forDuration: 1.2)
    XCTAssertTrue(app.buttons[entry].waitForExistence(timeout: 5), "no menu with \(entry)")
    sleep(1)
    attach(app, name)
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
