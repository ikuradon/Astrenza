import NostrKit
import XCTest

/// The account's custom emoji in the settings and the set a reaction is from, on the synthetic fixture
/// (`account-writer-reactions`, debug builds). No network; synthetic people and sets only.
final class EmojiListUITests: XCTestCase {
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

  @MainActor
  private func open(
    _ language: XCUIApplication = .inEnglish(), size: String? = nil, appearance: XCUIDevice.Appearance = .light
  ) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = language
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-reactions"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    app.openSettings("emoji")
    XCTAssertTrue(sets(app).firstMatch.waitForExistence(timeout: 5))
    return app
  }

  @MainActor
  private func sets(_ app: XCUIApplication) -> XCUIElementQuery { app.buttons.matching(identifier: "emoji.set") }

  @MainActor
  private func names(_ app: XCUIApplication) -> [String] {
    sets(app).allElementsBoundByIndex.map { $0.label.components(separatedBy: ",")[0] }
  }

  /// Every set the list names stands there, one that nobody has with where it was looked for. Another is added by its
  /// address, the order is changed, and the one nobody has is left.
  @MainActor
  func testSetsAreAddedPutInOrderAndLeft() throws {
    let app = open()
    XCTAssertEqual(names(app), ["Synthetic sea", "nowhere"])
    // Three pictures and one of the two sets of its list: nobody has the other.
    let count = app.staticTexts["emoji.count"]
    XCTAssertTrue(count.label.hasPrefix("1 set, 3 emoji, list of "), count.label)
    XCTAssertTrue(app.staticTexts["emoji.notFound"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["emoji.notFound"].label, "1 set was not found")
    let missing = NSPredicate(format: "label CONTAINS 'Not found' AND label CONTAINS 'relay.example.com'")
    XCTAssertTrue(sets(app).matching(missing).firstMatch.waitForExistence(timeout: 5))
    attach(app, "emoji-sets")

    let field = app.textFields["emoji.address"]
    field.tap()
    field.typeText("npub1")
    XCTAssertTrue(app.staticTexts["emoji.address.problem"].waitForExistence(timeout: 5))
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
    field.typeText(try Self.pets())
    app.buttons["emoji.open"].tap()
    let add = app.buttons["emojiSet.add"]
    XCTAssertTrue(add.waitForExistence(timeout: 5))
    XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "emojiSet.emoji").count, 3, "two of one name")
    sleep(1)
    attach(app, "emoji-set")
    add.tap()
    XCTAssertTrue(app.buttons["emojiSet.remove"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(sets(app).element(boundBy: 2).waitForExistence(timeout: 5))
    XCTAssertEqual(names(app), ["Synthetic sea", "nowhere", "Synthetic pets"])

    app.buttons["emoji.edit"].tap()
    let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
    XCTAssertTrue(handles.firstMatch.waitForExistence(timeout: 5))
    handles.element(boundBy: 2).press(forDuration: 0.6, thenDragTo: handles.firstMatch)
    sleep(1)
    attach(app, "emoji-sets-edit")
    app.buttons["emoji.edit"].tap()
    XCTAssertEqual(names(app).first, "Synthetic pets")
    let gone = sets(app).element(boundBy: 2)
    gone.swipeLeft()
    app.buttons["Delete"].tap()
    XCTAssertTrue(sets(app).element(boundBy: 2).waitForNonExistence(timeout: 5))
    XCTAssertEqual(names(app), ["Synthetic pets", "Synthetic sea"])
    sleep(1)
    attach(app, "emoji-sets-after")
  }

  @MainActor
  func testASingleEmojiIsRemoved() {
    let app = open(appearance: .dark)
    attach(app, "emoji-sets-dark")
    sets(app).firstMatch.tap()
    XCTAssertTrue(app.buttons["emojiSet.remove"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "emoji-set-dark")
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["emoji.own"].tap()
    let bird = app.descendants(matching: .any).matching(identifier: "emoji.single").firstMatch
    XCTAssertTrue(bird.waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "emoji-single")
    bird.swipeLeft()
    app.buttons["Delete"].tap()
    XCTAssertTrue(bird.waitForNonExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["emoji.own"].waitForNonExistence(timeout: 5))
  }

  @MainActor
  func testThePagesInLargeText() {
    let app = open(size: "UICTContentSizeCategoryAccessibilityL")
    attach(app, "emoji-sets-large")
    app.swipeUp()
    sleep(1)
    attach(app, "emoji-sets-large-below")
    app.swipeDown()
    sets(app).firstMatch.tap()
    XCTAssertTrue(app.buttons["emojiSet.remove"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "emoji-set-large")
  }

  @MainActor
  func testThePagesInJapanese() {
    let app = open(.inJapanese())
    XCTAssertTrue(app.staticTexts["emoji.notFound"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["emoji.notFound"].label, "セット1件が見つかりません")
    sleep(1)
    attach(app, "emoji-sets-japanese")
    sets(app).firstMatch.tap()
    XCTAssertTrue(app.buttons["emojiSet.remove"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "emoji-set-japanese")
  }

  /// The address of the fixture's "Synthetic pets", by the synthetic person 142.
  private static func pets() throws -> String {
    let maker = try XCTUnwrap(PublicKey(hex: String(repeating: "0", count: 62) + "8e"))
    let set = EventCoordinate(kind: EmojiList.setKind, pubkey: maker, identifier: "pets")
    return try NIP19Entity.naddr(AddressPointer(coordinate: set, relays: [])).bech32()
  }
}
