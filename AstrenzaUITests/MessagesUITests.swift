import XCTest

/// Direct messages (docs/spec.md, "Direct messages") on the synthetic account that has some (`FixtureMessages`). No
/// network: its relays are the fixture's own, and the one person it writes to answers by itself.
final class MessagesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(
    _ arguments: [String] = [], with fixture: String = "account-writer-messages", opening tab: String = "Messages"
  ) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture] + arguments
    app.launch()
    let button = app.tabBars.buttons[tab]
    XCTAssertTrue(button.waitForExistence(timeout: 10))
    button.tap()
    return app
  }

  /// The conversations with a badge for what is new, a stranger's behind "Requests", and the relays people write to.
  @MainActor
  func testTheListTheRequestsAndTheRelays() {
    let app = launch()
    let tab = app.tabBars.buttons["Messages"]
    let isNew = NSPredicate(format: "value CONTAINS '1'")
    XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: isNew, evaluatedWith: tab)], timeout: 15), .completed)
    let rows = app.buttons.matching(identifier: "messages.conversation")
    XCTAssertEqual(rows.count, 2)
    XCTAssertTrue(rows.element(boundBy: 0).label.contains("Example Friend"), rows.element(boundBy: 0).label)
    XCTAssertTrue(rows.element(boundBy: 0).label.contains("Unread"), rows.element(boundBy: 0).label)
    // A group's row has the name it was given, and says whose words these are.
    let group = rows.element(boundBy: 1).label
    XCTAssertTrue(group.contains("Synthetic lunch"), group)
    XCTAssertTrue(group.contains("Example Colleague Two: Fine with me too."), group)
    attach(app, "messages")
    attachDark(app, "messages-dark")
    rows.element(boundBy: 1).tap()
    XCTAssertTrue(app.navigationBars["Synthetic lunch"].waitForExistence(timeout: 5))
    XCTAssertTrue(message("Fine with me too.", in: app).waitForExistence(timeout: 5))
    attach(app, "messages-group")
    back(app)

    app.buttons["messages.requests"].tap()
    XCTAssertTrue(app.navigationBars["Requests"].waitForExistence(timeout: 5))
    XCTAssertEqual(rows.count, 1)
    XCTAssertTrue(rows.firstMatch.label.contains("Hello from a synthetic stranger."), rows.firstMatch.label)
    attach(app, "messages-requests")
    rows.firstMatch.tap()
    readTheLongMessage(app)
    back(app)
    XCTAssertTrue(app.navigationBars["Requests"].waitForExistence(timeout: 5))
    back(app)

    let choose = app.buttons["messages.chooseRelays"]
    XCTAssertTrue(choose.waitForExistence(timeout: 5))
    choose.tap()
    XCTAssertTrue(app.navigationBars["Message relays"].waitForExistence(timeout: 5))
    let relays = app.staticTexts.matching(identifier: "relays.relay")
    XCTAssertTrue(relays.firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(relays.count, 3)
    attach(app, "messages-relays")
    app.buttons["relays.save"].tap()
    let isSaved = NSPredicate(format: "isEnabled == false")
    let save = expectation(for: isSaved, evaluatedWith: app.buttons["relays.save"])
    XCTAssertEqual(XCTWaiter.wait(for: [save], timeout: 5), .completed)
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(choose.waitForNonExistence(timeout: 5))
  }

  /// Without the key nothing of the messages is left to read, and the tab says what is missing.
  @MainActor
  func testNoMessagesWithoutTheKey() {
    let app = launch()
    let row = app.buttons["messages.conversation"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    app.tabBars.buttons["Home"].tap()
    app.openSettings("signing")
    let remove = app.buttons["settings.removeKey"]
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    remove.tap()
    let confirm = app.buttons.matching(
      NSPredicate(format: "label == %@ AND identifier != %@", "Remove private key", "settings.removeKey")
    ).firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    attach(app, "remove-key")
    confirm.tap()
    XCTAssertTrue(app.secureTextFields["settings.key"].waitForExistence(timeout: 5))
    app.closeSettings()
    app.tabBars.buttons["Messages"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["messages.readOnly"].waitForExistence(timeout: 5))
    XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    attach(app, "messages-without-key")
    app.buttons["messages.openSettings"].tap()
    XCTAssertTrue(app.secureTextFields["settings.key"].waitForExistence(timeout: 5))
  }

  /// It opens at the newest message; what is read stays where it is while an answer comes, and while older ones load.
  @MainActor
  func testAConversationStaysWhereItIsRead() throws {
    let app = launch()
    openFriend(app)
    let newest = app.descendants(matching: .any)["conversation.newest"]
    XCTAssertTrue(message("A synthetic message that just came.", in: app).waitForExistence(timeout: 15))
    XCTAssertTrue(try shownMessages(app).last?.label.contains("just came") == true)
    attach(app, "conversation")

    write("A synthetic message of mine.", in: app)
    XCTAssertTrue(message("A synthetic message of mine.", in: app).waitForExistence(timeout: 5))
    attach(app, "conversation-sent")

    app.scrollViews["conversation"].swipeDown()
    let read = try XCTUnwrap(try shownMessages(app).first)
    XCTAssertTrue(newest.waitForExistence(timeout: 20))
    let after = try XCTUnwrap(try shownMessages(app).first { $0.label == read.label })
    XCTAssertEqual(after.frame.minY, read.frame.minY, accuracy: 1)
    attach(app, "conversation-held")
    newest.tap()
    XCTAssertTrue(newest.waitForNonExistence(timeout: 5))
    XCTAssertTrue(try shownMessages(app).last?.label.contains("A synthetic answer.") == true)

    // Page by page to the first one, which is of the old kind: each drag moves the text by about its own length.
    // The first one also takes the keyboard away.
    let area = app.scrollViews["conversation"]
    drag(area)
    // One that went while the test typed is still counted, below the screen.
    let (keyboard, screen) = (app.keyboards.firstMatch, app.windows.firstMatch.frame)
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5) || keyboard.frame.minY >= screen.maxY)
    for _ in 0..<40 {
      let shown = try shownMessages(app)
      if shown.contains(where: { $0.label.contains("less private") }) { break }
      let before = try XCTUnwrap(shown.first { $0.frame.minY > 120 })
      drag(area)
      let moved = try XCTUnwrap(
        try shownMessages(app, everywhere: true).first { $0.label == before.label }, "\(before.label) left")
      let distance = moved.frame.minY - before.frame.minY
      // A busy machine can lose a drag: then nothing moved at all, and the next one goes on.
      if distance == 0 { continue }
      XCTAssertEqual(distance, area.frame.height * 0.45, accuracy: 250, before.label)
    }
    XCTAssertTrue(try shownMessages(app).contains { $0.label.contains("less private") })
    attach(app, "conversation-old")
    attachDark(app, "conversation-old-dark")
  }

  /// To somebody by their address, who takes no messages: it says why, and nothing is lost. And from a profile.
  @MainActor
  func testANewMessage() {
    let app = launch()
    let new = app.buttons["messages.new"]
    XCTAssertTrue(new.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["messages.conversation"].firstMatch.waitForExistence(timeout: 10))
    new.tap()
    let to = app.textFields["newMessage.to"]
    XCTAssertTrue(to.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["newMessage.person"].firstMatch.waitForExistence(timeout: 5))
    attach(app, "new-message")
    to.tap()
    to.typeText("reader@example.com")
    app.buttons["newMessage.lookUp"].tap()
    XCTAssertTrue(app.navigationBars["Example Reader"].waitForExistence(timeout: 10))
    write("A synthetic first message.", in: app)
    let notSent = app.descendants(matching: .any)["message.notSent"].firstMatch
    XCTAssertTrue(notSent.waitForExistence(timeout: 10))
    attach(app, "conversation-not-sent")
    app.buttons["message.delete"].firstMatch.tap()
    XCTAssertTrue(notSent.waitForNonExistence(timeout: 5))

    // The tab bar is hidden in a conversation.
    back(app)
    app.tabBars.buttons["Home"].tap()
    let home = app.descendants(matching: .any)["timeline.list"].firstMatch
    XCTAssertTrue(home.waitForExistence(timeout: 10))
    let author = home.buttons.matching(identifier: "row.name").allElementsBoundByIndex.first(where: \.isHittable)
    author?.tap()
    let menu = app.buttons["profile.menu"]
    XCTAssertTrue(menu.waitForExistence(timeout: 5))
    menu.tap()
    app.buttons["profile.message"].tap()
    XCTAssertTrue(app.buttons["conversation.send"].waitForExistence(timeout: 5))
    attach(app, "conversation-from-profile")
  }

  /// The screens at the largest usual text size, in the dark.
  @MainActor
  func testTheScreensAtALargeTextSize() {
    XCUIDevice.shared.appearance = .dark
    defer { XCUIDevice.shared.appearance = .light }
    let size = "UICTContentSizeCategoryAccessibilityXL"
    let app = launch(["-UIPreferredContentSizeCategoryName", size])
    XCTAssertTrue(app.buttons["messages.conversation"].firstMatch.waitForExistence(timeout: 10))
    attach(app, "messages-large")
    app.buttons["messages.chooseRelays"].tap()
    XCTAssertTrue(app.navigationBars["Message relays"].waitForExistence(timeout: 5))
    attach(app, "messages-relays-large")
    back(app)
    openFriend(app)
    XCTAssertTrue(message("A synthetic message that just came.", in: app).waitForExistence(timeout: 15))
    attach(app, "conversation-large")
  }

  // MARK: - Steps

  /// Its bubble shows the start, a sheet all of it.
  @MainActor
  private func readTheLongMessage(_ app: XCUIApplication) {
    let more = app.buttons["message.more"]
    XCTAssertTrue(more.waitForExistence(timeout: 5))
    XCTAssertTrue(message("The end of it.", in: app).waitForNonExistence(timeout: 5))
    attach(app, "conversation-long")
    more.tap()
    let whole = app.descendants(matching: .any).matching(identifier: "message.whole")
      .matching(NSPredicate(format: "label CONTAINS 'The end of it.' OR value CONTAINS 'The end of it.'")).firstMatch
    XCTAssertTrue(whole.waitForExistence(timeout: 5))
    attach(app, "message-whole")
    app.buttons["message.done"].tap()
    XCTAssertTrue(whole.waitForNonExistence(timeout: 5))
  }

  @MainActor
  private func openFriend(_ app: XCUIApplication) {
    let friend = app.buttons.matching(identifier: "messages.conversation")
      .matching(NSPredicate(format: "label CONTAINS 'Example Friend'")).firstMatch
    XCTAssertTrue(friend.waitForExistence(timeout: 10))
    friend.tap()
    XCTAssertTrue(app.navigationBars["Example Friend"].waitForExistence(timeout: 5))
  }

  /// Down by 0.45 of its height, slowly: it coasts on a little, and by far less than a page of messages is high.
  @MainActor
  private func drag(_ area: XCUIElement) {
    area.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).press(
      forDuration: 0.05, thenDragTo: area.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
      withVelocity: 500, thenHoldForDuration: 0.3)
  }

  @MainActor
  private func back(_ app: XCUIApplication) { app.navigationBars.buttons.firstMatch.tap() }

  @MainActor
  private func write(_ text: String, in app: XCUIApplication) {
    let field = app.descendants(matching: .any)["conversation.text"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText(text)
    app.buttons["conversation.send"].tap()
  }

  @MainActor
  private func message(_ text: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "message")
      .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// The messages in sight, from one snapshot, the topmost first; `everywhere`: those above and below too.
  @MainActor
  private func shownMessages(
    _ app: XCUIApplication, everywhere: Bool = false
  ) throws -> [(label: String, frame: CGRect)] {
    let area = app.scrollViews["conversation"]
    let sight = area.frame.insetBy(dx: 0, dy: 100)
    var found: [(label: String, frame: CGRect)] = []
    var waiting: [any XCUIElementSnapshot] = [try area.snapshot()]
    while let element = waiting.popLast() {
      if element.identifier == "message" { found.append((element.label, element.frame)) }
      waiting += element.children
    }
    return found.filter { everywhere || sight.intersects($0.frame) }.sorted { $0.frame.minY < $1.frame.minY }
  }

  @MainActor
  private func attachDark(_ app: XCUIApplication, _ name: String) {
    XCUIDevice.shared.appearance = .dark
    // The change is animated, and nothing says when it is done.
    Thread.sleep(forTimeInterval: 1)
    attach(app, name)
    XCUIDevice.shared.appearance = .light
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

// MARK: - With a remote signer

extension MessagesUITests {
  /// With a remote signer that does not allow it yet: it is asked about three messages, then only when the user wants
  /// it, and opens them all. What the account writes is sealed there too.
  @MainActor
  func testMessagesWithARemoteSigner() {
    let app = launch(with: "account-signer-messages")
    let notice = app.descendants(matching: .any)["messages.signer"].firstMatch
    XCTAssertTrue(notice.waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["messages.conversation"].waitForNonExistence(timeout: 5))
    attach(app, "messages-signer")
    attachDark(app, "messages-signer-dark")
    app.buttons["messages.openSettings"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["settings.signer"].waitForExistence(timeout: 5))
    XCTAssertTrue(
      app.descendants(matching: .any)["settings.signer.relay"].firstMatch.label.contains("On this iPhone"))
    attach(app, "messages-signer-settings")
    app.closeSettings()

    app.buttons["messages.askSigner"].tap()
    let rows = app.buttons.matching(identifier: "messages.conversation")
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
    attach(app, "messages-signer-reads")
    openFriend(app)
    write("Sealed by a remote signer.", in: app)
    XCTAssertTrue(message("A synthetic answer.", in: app).waitForExistence(timeout: 30))
    attach(app, "conversation-signer")
  }

  /// How that looks with a very large text.
  @MainActor
  func testTheSignersNoticeAtALargeTextSize() {
    let size = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    let app = launch(size, with: "account-signer-messages")
    XCTAssertTrue(app.descendants(matching: .any)["messages.signer"].firstMatch.waitForExistence(timeout: 15))
    attach(app, "messages-signer-large")
    let ask = app.buttons["messages.askSigner"]
    for _ in 0..<3 where !ask.isHittable { app.swipeUp() }
    attach(app, "messages-signer-large-end")
    app.tabBars.buttons["Home"].tap()
    attach(app, "home-large")
    app.openSettings()
    attach(app, "settings-large")
  }
}
