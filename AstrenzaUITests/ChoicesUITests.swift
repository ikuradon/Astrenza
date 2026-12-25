import XCTest

/// What is chosen for the whole app (docs/spec.md, "Display", "Links", "Gestures and feedback" and "Show event"), on the
/// synthetic accounts. No network.
final class ChoicesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func launch(
    _ fixture: String, first: String, as app: XCUIApplication = .inEnglish()
  ) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    app.launch()
    XCTAssertTrue(row(app, first).waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// Picks an entry of a picker on the settings' page that is open.
  @MainActor
  private func pick(_ entry: String, of picker: String, in app: XCUIApplication) {
    let button = app.buttons[picker]
    for _ in 0..<4 where !button.isHittable { app.swipeUp(velocity: .slow) }
    button.tap()
    // The menu's, not a button with that name under a post behind the settings.
    let format = "label == %@ AND NOT identifier BEGINSWITH 'row.'"
    let choice = app.buttons.matching(NSPredicate(format: format, entry)).firstMatch
    XCTAssertTrue(choice.waitForExistence(timeout: 5), entry)
    choice.tap()
    XCTAssertTrue(choice.waitForNonExistence(timeout: 5), entry)
  }

  @MainActor
  private func turn(_ name: String, in app: XCUIApplication) {
    let toggle = app.switches[name].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5), name)
    for _ in 0..<4 where !toggle.isHittable { app.swipeUp(velocity: .slow) }
    let before = toggle.value as? String
    toggle.switches.firstMatch.tap()
    XCTAssertNotEqual(toggle.value as? String, before, name)
  }

  /// The posts on the page show each choice at once, those of Home take it over under the sheet, and the one that was
  /// being read stands where it stood.
  @MainActor
  func testDisplayChangesThePostsAndKeepsTheOneBeingRead() {
    let texts = [
      "Rows: a new post.", "Rows: a post by somebody with long names.", "Rows: a post by nobody known.",
      "Rows: a post without zaps.",
    ]
    let app = launch("account-writer-rows", first: "Rows: a new post.")
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -190)), withVelocity: .slow,
      thenHoldForDuration: 0.3)
    // The first one of which more than half shows is the one being read.
    let bar = app.navigationBars.firstMatch.frame.maxY
    let read = texts.map { row(app, $0) }.first { $0.exists && $0.frame.midY > bar } ?? row(app, texts[2])
    XCTAssertTrue(read.exists)
    let before = read.frame

    app.openSettings("display")
    attach(app, "display")
    pick("Compact", of: "settings.density", in: app)
    pick("Small", of: "settings.pictureSize", in: app)
    attach(app, "display-compact")
    app.closeSettings()
    XCTAssertLessThan(read.frame.height, before.height - 5)
    XCTAssertEqual(read.frame.minY, before.minY, accuracy: 1)
    attach(app, "display-compact-home")

    app.openSettings("display")
    turn("settings.followsTextSize", in: app)
    let slider = app.sliders["settings.textSize"]
    XCTAssertTrue(slider.waitForExistence(timeout: 5))
    slider.adjust(toNormalizedSliderPosition: 0.7)
    pick("Roomy", of: "settings.density", in: app)
    // Back to the top, with a finger below the posts, which stay.
    let page = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
    for _ in 0..<2 {
      page.press(forDuration: 0.05, thenDragTo: page.withOffset(CGVector(dx: 0, dy: 300)))
    }
    pick("Dark", of: "settings.appearance", in: app)
    Thread.sleep(forTimeInterval: 1)
    attach(app, "display-roomy-large-dark")
    app.closeSettings()
    XCTAssertGreaterThan(read.frame.height, before.height + 20)
    XCTAssertEqual(read.frame.minY, before.minY, accuracy: 1)
    attach(app, "display-roomy-large-dark-home")

    // As iOS has it again.
    app.openSettings("display")
    turn("settings.followsTextSize", in: app)
    XCTAssertTrue(slider.waitForNonExistence(timeout: 5))
    pick("Normal", of: "settings.density", in: app)
    app.closeSettings()
    XCTAssertEqual(read.frame.height, before.height, accuracy: 1)
    XCTAssertEqual(read.frame.minY, before.minY, accuracy: 1)
  }

  /// A swipe does what was chosen for it, and one with nothing does not move the post.
  @MainActor
  func testASwipeDoesWhatWasChosen() {
    let note = "Synthetic note 39"
    let app = launch("account-writer", first: note)
    app.openSettings("gestures")
    pick("React", of: "settings.swipe.shortRight", in: app)
    pick("Nothing", of: "settings.swipe.shortLeft", in: app)
    pick("Same as short", of: "settings.swipe.longLeft", in: app)
    turn("settings.haptics", in: app)
    attach(app, "gestures")
    app.closeSettings()
    let post = row(app, note)
    let start = post.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
    func swipe(_ x: CGFloat) {
      start.press(
        forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: x, dy: 0)), withVelocity: .slow,
        thenHoldForDuration: 0.1)
    }
    swipe(-185)
    XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1))
    XCTAssertTrue(post.isHittable, "the swipe to the left opened something")
    swipe(110)
    XCTAssertTrue(post.buttons["row.action.react"].wait(for: \.isSelected, toEqual: true, timeout: 5))
  }

  // MARK: - Show event

  /// Nobody sees the entry who did not ask for it. Then it is on a post, a person and a message, and a message's text
  /// shows only at a tap.
  @MainActor
  func testShowEventOnAPostAPersonAndAMessage() {
    let note = "Synthetic note 39"
    let app = launch("account-writer-messages", first: note)
    let entry = app.buttons["Show event"]
    row(app, note).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(forDuration: 1)
    XCTAssertTrue(app.buttons["Copy text"].waitForExistence(timeout: 5))
    XCTAssertFalse(entry.exists)
    app.closeMenu(with: "Copy text")
    app.openSettings("advanced")
    turn("settings.developerMode", in: app)
    attach(app, "developer-mode")
    app.closeSettings()

    row(app, note).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(forDuration: 1)
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    attach(app, "event-menu")
    entry.tap()
    XCTAssertTrue(json(app).contains(#""kind": 1,"#) && json(app).contains(note), json(app))
    attach(app, "event-post")
    app.buttons["event.done"].tap()

    row(app, note).buttons["row.name"].tap()
    app.buttons["profile.menu"].tap()
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    entry.tap()
    XCTAssertTrue(json(app).contains(#""kind": 0,"#), json(app))
    attach(app, "event-person")
    app.buttons["event.done"].tap()

    openAMessage(app, tab: "Messages")
    attach(app, "event-message-menu")
    entry.tap()
    XCTAssertTrue(json(app).contains(#""kind": 1059,"#), json(app))
    XCTAssertFalse(everything(app).contains("synthetic message"), "the text shows before the tap")
    attach(app, "event-message")
    decrypt(app)
    XCTAssertTrue(everything(app).contains("synthetic message"), everything(app))
    attach(app, "event-message-decrypted")
  }

  @MainActor
  func testShowEventInJapaneseInTheDarkAtALargeTextSize() {
    let note = "Synthetic note 39"
    let japanese = XCUIApplication.inJapanese()
    XCUIDevice.shared.appearance = .dark
    japanese.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
    let app = launch("account-writer-messages", first: note, as: japanese)
    app.openSettings("advanced")
    turn("settings.developerMode", in: app)
    app.closeSettings()
    openAMessage(app, tab: "メッセージ")
    app.buttons["イベントを表示"].tap()
    XCTAssertFalse(json(app).isEmpty)
    attach(app, "event-message-ja-dark")
    decrypt(app)
    attach(app, "event-message-decrypted-ja-dark")
  }

  /// The menu of a message in the first conversation is open after it.
  @MainActor
  private func openAMessage(_ app: XCUIApplication, tab: String) {
    app.tabBars.buttons[tab].tap()
    let friend = app.buttons.matching(identifier: "messages.conversation").firstMatch
    XCTAssertTrue(friend.waitForExistence(timeout: 10))
    friend.tap()
    let message = app.descendants(matching: .any).matching(identifier: "message")
      .matching(NSPredicate(format: "label CONTAINS 'A synthetic message that just came.'")).firstMatch
    XCTAssertTrue(message.waitForExistence(timeout: 15))
    message.press(forDuration: 1)
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label IN {'Copy', 'コピー'}")).firstMatch.waitForExistence(timeout: 5))
  }

  @MainActor
  private func decrypt(_ app: XCUIApplication) {
    let show = app.buttons["event.decrypted.show"]
    for _ in 0..<8 where !(show.exists && show.isHittable) { app.swipeUp(velocity: .slow) }
    show.tap()
    XCTAssertTrue(show.waitForNonExistence(timeout: 5))
    app.swipeUp()
  }

  @MainActor
  private func json(_ app: XCUIApplication) -> String {
    let text = app.textViews["event.json"].firstMatch
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    return text.value as? String ?? ""
  }

  @MainActor
  private func everything(_ app: XCUIApplication) -> String {
    app.textViews.matching(identifier: "event.json").allElementsBoundByIndex.compactMap { $0.value as? String }
      .joined(separator: "\n")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
