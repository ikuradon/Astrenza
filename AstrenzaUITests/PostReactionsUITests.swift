import XCTest

/// The reactions under an opened post on the synthetic fixture (`account-writer-reactions`, debug builds): the chips, one
/// more emoji and back, the sheet to choose one, and who it was. No network; synthetic people only.
final class PostReactionsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Opens the fixture note people reacted to, from the quote of it in Home, down to its chips.
  @MainActor
  private func open(
    _ fixture: String = "account-writer-reactions", size: String? = nil, appearance: XCUIDevice.Appearance = .light,
    language: XCUIApplication = .inEnglish()
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = language
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    let home = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(home.waitForExistence(timeout: 20))
    let quoted = home.buttons.matching(identifier: "row.quote.note").firstMatch
    for _ in 0..<20 {
      if quoted.exists, quoted.frame.minY > app.navigationBars.firstMatch.frame.maxY,
        quoted.frame.maxY < app.buttons["home.compose"].frame.minY - 10
      {
        break
      }
      home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7)).press(
        forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.45)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    quoted.tap()
    let detail = app.descendants(matching: .any)["post.detail"]
    XCTAssertTrue(detail.waitForExistence(timeout: 10), "no post opened")
    let add = app.buttons["reaction.add"]
    for _ in 0..<6 where !(add.exists && add.isHittable) { detail.swipeUp(velocity: .slow) }
    XCTAssertTrue(add.isHittable, "no reactions under the post")
    sleep(1)
    return app
  }

  @MainActor
  private func chip(_ app: XCUIApplication, _ label: String) -> XCUIElement {
    app.buttons.matching(identifier: "reaction.chip").matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  /// A tap reacts with the same emoji, a second one takes only that back, and the sheet adds one of the account's own.
  @MainActor
  func testAnEmojiIsAddedAndTakenBack() {
    let app = open()
    // This account mutes one of the twelve.
    XCTAssertTrue(chip(app, "11 people reacted with heart").waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons["post.reposts"].label, "Reposted by 3 people")
    attach(app, "reactions")
    chip(app, "3 people reacted with 🎉").tap()
    let own = chip(app, "4 people reacted with 🎉")
    XCTAssertTrue(own.waitForExistence(timeout: 5))
    XCTAssertTrue(own.isSelected)
    XCTAssertFalse(app.buttons["row.action.react"].firstMatch.isSelected, "another emoji filled the heart")
    attach(app, "reactions-own")
    own.tap()
    XCTAssertTrue(chip(app, "3 people reacted with 🎉").waitForExistence(timeout: 5))

    app.buttons["reaction.add"].tap()
    let fish = app.buttons.matching(NSPredicate(format: "label == 'synthetic_fish'")).firstMatch
    XCTAssertTrue(app.buttons["emoji.close"].waitForExistence(timeout: 5))
    let sheet = app.collectionViews.containing(.button, identifier: "emoji.choice").firstMatch
    // Three pictures and one of the two sets of its list: nobody has the other.
    let count = app.staticTexts["emoji.count"]
    for _ in 0..<4 where !(count.exists && count.isHittable) { sheet.swipeUp(velocity: .slow) }
    XCTAssertTrue(count.label.hasPrefix("1 set, 3 emoji, list of "), count.label)
    XCTAssertEqual(app.staticTexts["emoji.notFound"].label, "1 set was not found")
    attach(app, "reactions-count")
    for _ in 0..<4 where !(fish.exists && fish.isHittable) { sheet.swipeUp() }
    sleep(1)
    attach(app, "reactions-choose")
    fish.tap()
    XCTAssertTrue(chip(app, "1 person reacted with synthetic_fish").waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "reactions-chosen")
  }

  @MainActor
  func testAnyEmojiIsFound() {
    let app = open()
    app.buttons["reaction.add"].tap()
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("rocket")
    let rocket = app.buttons.matching(NSPredicate(format: "label == '🚀'")).firstMatch
    XCTAssertTrue(rocket.waitForExistence(timeout: 5))
    // iOS 27 puts the keyboard on the screen away while a test types: the sheet sinks, and rises when it comes back.
    var place = rocket.frame
    var since = Date()
    let end = Date().addingTimeInterval(15)
    while Date() < end && Date().timeIntervalSince(since) < 2.5 {
      if rocket.frame != place { (place, since) = (rocket.frame, Date()) }
      usleep(100_000)
    }
    attach(app, "reactions-search")
    rocket.tap()
    XCTAssertTrue(chip(app, "1 person reacted with 🚀").waitForExistence(timeout: 5))
  }

  /// As it is typed, before it is converted.
  @MainActor
  func testAnEmojiIsFoundByItsJapaneseName() {
    let app = open(appearance: .dark, language: .inJapanese())
    app.buttons["reaction.add"].tap()
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("ねこ")
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == '🐱'")).firstMatch.waitForExistence(timeout: 5))
    sleep(2)
    attach(app, "reactions-search-japanese")
  }

  /// A long press names the first and reacts with nothing; the list has all, and a tap on one opens the profile.
  @MainActor
  func testALongPressSaysWhoItWas() {
    let app = open()
    chip(app, "11 people reacted with heart").press(forDuration: 1.2)
    let all = app.buttons["Show all 11"]
    XCTAssertTrue(all.waitForExistence(timeout: 5), "no menu")
    sleep(1)
    attach(app, "reactions-menu")
    all.tap()
    // The sheet opens at half its height, with the newest first.
    let person = app.buttons.matching(
      NSPredicate(format: "identifier == 'people.person' AND label BEGINSWITH 'Example Person 134'")
    ).firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "reactions-people")
    person.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(chip(app, "11 people reacted with heart").waitForExistence(timeout: 5), "the press reacted")
    chip(app, "1 person reacted with \u{1F525}").press(forDuration: 1.2)
    XCTAssertTrue(app.buttons["Show 1 person"].waitForExistence(timeout: 5))
    attach(app, "reactions-menu-one")
  }

  /// A custom emoji leads to the set it is from, which this account does not have yet.
  @MainActor
  func testACustomEmojiLeadsToItsSet() {
    let app = open()
    chip(app, "1 person reacted with synthetic_cat").press(forDuration: 1.2)
    let entry = app.buttons["Emoji set of Example Person 142"]
    XCTAssertTrue(entry.waitForExistence(timeout: 5), "no way to the set")
    sleep(1)
    attach(app, "reactions-menu-set")
    entry.tap()
    let add = app.buttons["emojiSet.add"]
    XCTAssertTrue(add.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "reactions-set")
    add.tap()
    XCTAssertTrue(app.buttons["emojiSet.remove"].waitForExistence(timeout: 5))
    app.buttons["emojiSet.close"].tap()
    XCTAssertTrue(chip(app, "1 person reacted with synthetic_cat").waitForExistence(timeout: 5), "the press reacted")
  }

  /// A read-only account sees them and is told what is missing.
  @MainActor
  func testTheReactionsInTheDarkAndWithLargeText() {
    let app = open("account-reactions", appearance: .dark)
    XCTAssertTrue(chip(app, "12 people reacted with heart").waitForExistence(timeout: 5))
    attach(app, "reactions-dark")
    chip(app, "3 people reacted with 🎉").tap()
    let alert = app.alerts["Read-only account"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.buttons["OK"].tap()
    XCTAssertTrue(chip(app, "3 people reacted with 🎉").waitForExistence(timeout: 5))
    let large = open(size: "UICTContentSizeCategoryAccessibilityL")
    attach(large, "reactions-large")
    large.buttons["reaction.add"].tap()
    XCTAssertTrue(large.buttons["emoji.close"].waitForExistence(timeout: 5))
    sleep(1)
    attach(large, "reactions-choose-large")
    let missing = large.staticTexts["emoji.notFound"]
    let sheet = large.collectionViews.containing(.button, identifier: "emoji.choice").firstMatch
    for _ in 0..<8 where !(missing.exists && missing.isHittable) { sheet.swipeUp(velocity: .slow) }
    XCTAssertTrue(missing.isHittable)
    attach(large, "reactions-count-large")
  }
}
