import XCTest

/// The app in Japanese (docs/localisation.md) on the synthetic account that writes and has messages: every main screen
/// and every page of the settings, at the default text size and at an accessibility size, each attached as a screenshot.
/// Nothing on them is a text of the app that is still English. No network.
final class JapaneseUITests: XCTestCase {
  /// The catalog's English texts whose Japanese is another one.
  private var english: Set<String> = []

  override func setUpWithError() throws {
    continueAfterFailure = false
    let catalog = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../Astrenza/Localizable.xcstrings").standardizedFileURL
    let file = try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any]
    let entries = try XCTUnwrap(file?["strings"] as? [String: [String: Any]])
    for (key, entry) in entries {
      let localizations = entry["localizations"] as? [String: [String: Any]]
      let japanese = localizations?["ja"]?["stringUnit"] as? [String: String]
      if let value = japanese?["value"], value != key { english.insert(key) }
    }
    XCTAssertGreaterThan(english.count, 500)
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testEveryScreenSpeaksJapanese() throws {
    try walk(Look(name: "default"))
  }

  @MainActor
  func testEveryScreenSpeaksJapaneseAtAnAccessibilitySize() throws {
    try walk(Look(name: "large", appearance: .dark, size: "UICTContentSizeCategoryAccessibilityL"))
  }

  /// The first screen, where an account is entered.
  @MainActor
  func testTheEntrySpeaksJapanese() throws {
    let app = XCUIApplication.inJapanese()
    app.launchArguments += ["-AstrenzaAccountFixture", "entry"]
    app.launch()
    let field = app.textFields["entry.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    try check(app, at: "entry", Look(name: "default"))
    app.buttons["entry.connectSigner"].tap()
    let cancel = app.buttons["signer.cancel"]
    XCTAssertTrue(cancel.waitForExistence(timeout: 10))
    try check(app, at: "signer", Look(name: "default"))
    cancel.tap()
    XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
    field.tap()
    field.typeText("reader@example.com\n")
    XCTAssertTrue(app.descendants(matching: .any)["entry.confirm"].firstMatch.waitForExistence(timeout: 10))
    try check(app, at: "entry-found", Look(name: "default"))
  }

  private struct Look {
    let name: String
    var appearance = XCUIDevice.Appearance.light
    var size: String?
  }

  @MainActor
  private func launch(_ fixture: String, _ look: Look) -> XCUIApplication {
    XCUIDevice.shared.appearance = look.appearance
    let app = XCUIApplication.inJapanese()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size = look.size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    return app
  }

  @MainActor
  private func walk(_ look: Look) throws {
    let app = launch("account-writer-messages", look)
    XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 10))
    try home(app, look)
    try tabs(app, look)
    app.tabBars.buttons["ホーム"].tap()
    try settings(app, look)
  }

  /// Home with its menus, the timelines, the composer, a post's menu, the zap sheet and a post's detail.
  @MainActor
  private func home(_ app: XCUIApplication, _ look: Look) throws {
    try check(app, at: "home", look)
    app.buttons["home.timeline"].tap()
    let edit = app.buttons["timelines.edit"]
    XCTAssertTrue(edit.waitForExistence(timeout: 5))
    try check(app, at: "home-timelines", look)
    edit.tap()
    let add = app.buttons["timelines.add"]
    XCTAssertTrue(add.waitForExistence(timeout: 5))
    try check(app, at: "timelines", look)
    add.tap()
    XCTAssertTrue(app.navigationBars["新しいタイムライン"].waitForExistence(timeout: 5))
    try check(app, at: "timelines-new", look)
    back(app)
    app.buttons["timelines.done"].tap()
    XCTAssertTrue(add.waitForNonExistence(timeout: 5))

    app.buttons["home.compose"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.text"].waitForExistence(timeout: 5))
    try check(app, at: "composer", look)
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(app.buttons["composer.cancel"].waitForNonExistence(timeout: 5))

    let post = app.staticTexts["A synthetic post of the account's own."].firstMatch
    try reach(post, in: app)
    post.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(forDuration: 1)
    let copy = app.buttons["本文をコピー"]
    XCTAssertTrue(copy.waitForExistence(timeout: 5))
    try check(app, at: "post-menu", look)
    copy.tap()
    XCTAssertTrue(copy.waitForNonExistence(timeout: 5))
    let zap = app.buttons["row.action.zap"].firstMatch
    try reach(zap, in: app)
    zap.tap()
    XCTAssertTrue(app.buttons["zap.close"].waitForExistence(timeout: 5))
    try check(app, at: "zap", look)
    app.buttons["zap.close"].tap()
    XCTAssertTrue(app.buttons["zap.close"].waitForNonExistence(timeout: 5))

    let folded = app.staticTexts["続きを読む"].firstMatch
    try reach(folded, in: app)
    folded.tap()
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 10))
    try check(app, at: "post", look)
    back(app)
  }

  /// Mentions, messages, a search and the own profile.
  @MainActor
  private func tabs(_ app: XCUIApplication, _ look: Look) throws {
    app.tabBars.buttons["通知"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["row.activity.post"].firstMatch.waitForExistence(timeout: 5))
    try check(app, at: "mentions", look)

    app.tabBars.buttons["メッセージ"].tap()
    let conversation = app.buttons["messages.conversation"].firstMatch
    XCTAssertTrue(conversation.waitForExistence(timeout: 15))
    try check(app, at: "messages", look)
    app.buttons["messages.new"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["newMessage.to"].firstMatch.waitForExistence(timeout: 5))
    try check(app, at: "messages-new", look)
    app.navigationBars["新規メッセージ"].buttons["キャンセル"].tap()
    conversation.tap()
    XCTAssertTrue(app.descendants(matching: .any)["conversation.text"].waitForExistence(timeout: 5))
    try check(app, at: "conversation", look)
    back(app)

    app.tabBars.buttons["検索"].tap()
    let field = app.textFields["search.field"]
    XCTAssertTrue(app.descendants(matching: .any)["search.hint"].waitForExistence(timeout: 5))
    try check(app, at: "search", look)
    field.tap()
    // Sent off while the keyboard still comes, the search would leave it over the tabs.
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    field.typeText("walk")
    XCTAssertTrue(app.staticTexts["このiPhone内"].waitForExistence(timeout: 5))
    try check(app, at: "search-found", look)
    // The keyboard's own key, as a person taps it: a typed return leaves iOS 27's Kana keyboard standing over the tabs.
    let key = app.keyboards.buttons["Search"]
    if key.waitForExistence(timeout: 5) { key.tap() } else { field.typeText("\n") }
    // Below what this phone holds, which at a large text is a screen away.
    let answered = app.descendants(matching: .any)["search.answered"].firstMatch
    for _ in 0..<10 where !answered.waitForExistence(timeout: 1) { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(answered.exists)
    try check(app, at: "search-relays", look)

    app.tabBars.buttons["プロフィール"].tap()
    let edit = app.buttons["profile.edit"]
    XCTAssertTrue(edit.waitForExistence(timeout: 5))
    try check(app, at: "profile", look)
    edit.tap()
    XCTAssertTrue(app.buttons["editor.cancel"].waitForExistence(timeout: 5))
    try check(app, at: "profile-editor", look)
    app.buttons["editor.cancel"].tap()
    XCTAssertTrue(app.buttons["editor.cancel"].waitForNonExistence(timeout: 5))
  }

  /// The settings from top to bottom, then each of their pages.
  @MainActor
  private func settings(_ app: XCUIApplication, _ look: Look) throws {
    let picture = app.buttons["home.accounts"]
    XCTAssertTrue(picture.waitForExistence(timeout: 5))
    picture.tap()
    let entry = app.buttons["home.settings"]
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    try check(app, at: "accounts", look)
    entry.tap()
    XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 10))
    let last = app.descendants(matching: .any)["settings.licences"].firstMatch
    for screen in 1...20 {
      try check(app, at: "settings-\(screen)", look)
      if last.exists, last.isHittable { break }
      app.swipeUp(velocity: .slow)
    }
    let pages = [
      "licences", "diagnostics", "dataUse", "storage", "zaps", "pictureServer", "mediaServer", "appIcon", "tabs",
      "mutes", "messageRelays", "ownRelays",
    ]
    for page in pages {
      let link = app.descendants(matching: .any)["settings.\(page)"].firstMatch
      // Wholly below the bar, which would take the tap.
      let top = app.navigationBars["設定"].frame.maxY
      for _ in 0..<20 where !link.exists || link.frame.minY < top { app.swipeDown(velocity: .slow) }
      link.tap()
      XCTAssertTrue(app.navigationBars["設定"].waitForNonExistence(timeout: 5), page)
      try check(app, at: "settings-\(page)", look)
      app.swipeUp()
      try check(app, at: "settings-\(page)-below", look)
      if page == "dataUse" { try countedRelay(app, look) }
      back(app)
      XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 5), page)
    }
  }

  @MainActor
  private func countedRelay(_ app: XCUIApplication, _ look: Look) throws {
    let relay = app.descendants(matching: .any)["dataUse.relay"].firstMatch
    for _ in 0..<10 where !relay.exists || !relay.isHittable { app.swipeUp(velocity: .slow) }
    relay.tap()
    XCTAssertTrue(app.navigationBars["リレー"].waitForExistence(timeout: 5))
    try check(app, at: "settings-dataUse-relay", look)
    app.swipeUp()
    try check(app, at: "settings-dataUse-relay-below", look)
    back(app)
  }

  @MainActor
  private func back(_ app: XCUIApplication) { app.navigationBars.buttons.firstMatch.tap() }

  /// Scrolls Home by its edge until `element` is between the bar and the button that opens the composer.
  @MainActor
  private func reach(_ element: XCUIElement, in app: XCUIApplication) throws {
    let home = app.descendants(matching: .any)["timeline.list"]
    let bar = app.navigationBars.firstMatch.frame.maxY
    let bottom = app.buttons["home.compose"].frame.minY - 10
    for _ in 0..<40 {
      if element.exists, element.frame.minY > bar, element.frame.maxY < bottom { return }
      home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7)).press(
        forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.45)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    XCTFail("\(element) never showed")
  }

  /// Attaches the screen, and fails for every text on it that the catalog has in Japanese.
  @MainActor
  private func check(_ app: XCUIApplication, at screen: String, _ look: Look) throws {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "ja-\(look.name)-\(screen)"
    attachment.lifetime = .keepAlways
    add(attachment)
    let left = texts(of: try app.snapshot()).filter(english.contains)
    XCTAssertEqual(left, [], "\(screen) at \(look.name)")
  }

  /// All but the keyboard's, which speaks the language of its layout.
  @MainActor
  private func texts(of element: any XCUIElementSnapshot) -> [String] {
    guard element.elementType != .keyboard else { return [] }
    let own = [element.label, element.value as? String, element.placeholderValue].compactMap(\.self)
    return own + element.children.flatMap(texts(of:))
  }
}

/// What a relay asks over Home. The answer is kept, so the question has to be understood.
extension JapaneseUITests {
  @MainActor
  func testARelaysQuestionSpeaksJapanese() throws {
    for look in [
      Look(name: "default"), Look(name: "large", appearance: .dark, size: "UICTContentSizeCategoryAccessibilityL"),
    ] {
      let app = launch("account-writer-question", look)
      let question = app.descendants(matching: .any)["home.relayQuestion"]
      XCTAssertTrue(question.waitForExistence(timeout: 10))
      XCTAssertEqual(question.label, "relay.example.comが、このアカウントでのログインを求めています")
      try check(app, at: "relay-question", look)
    }
  }
}

/// A post with its conversation and what people did with it.
extension JapaneseUITests {
  @MainActor
  func testAConversationSpeaksJapanese() throws {
    try walkAConversation(Look(name: "default"))
  }

  @MainActor
  func testAConversationSpeaksJapaneseAtAnAccessibilitySize() throws {
    try walkAConversation(Look(name: "large", appearance: .dark, size: "UICTContentSizeCategoryAccessibilityL"))
  }

  @MainActor
  private func walkAConversation(_ look: Look) throws {
    let app = launch("account-writer-reactions", look)
    let home = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(home.waitForExistence(timeout: 10))
    let quoted = home.buttons.matching(identifier: "row.quote.note").firstMatch
    try reach(quoted, in: app)
    quoted.tap()
    let detail = app.descendants(matching: .any)["post.detail"]
    XCTAssertTrue(detail.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["row.replyingTo"].firstMatch.waitForExistence(timeout: 5))
    try check(app, at: "conversation-post", look)

    let add = app.buttons["reaction.add"]
    for _ in 0..<8 where !(add.exists && add.isHittable) { detail.swipeUp(velocity: .slow) }
    let hearts = app.buttons["11人がハートでリアクション"]
    XCTAssertTrue(hearts.exists)
    XCTAssertTrue(app.buttons["3人がリポスト"].exists)
    try check(app, at: "reactions", look)
    add.tap()
    XCTAssertTrue(app.buttons["emoji.close"].waitForExistence(timeout: 5))
    try check(app, at: "reactions-choose", look)
    app.buttons["emoji.close"].tap()
    XCTAssertTrue(app.buttons["emoji.close"].waitForNonExistence(timeout: 5))
    hearts.press(forDuration: 1.2)
    let all = app.buttons["一覧を表示（11人）"]
    XCTAssertTrue(all.waitForExistence(timeout: 5))
    try check(app, at: "reactions-menu", look)
    all.tap()
    XCTAssertTrue(app.buttons["people.close"].waitForExistence(timeout: 5))
    try check(app, at: "reactions-people", look)
    app.buttons["people.close"].tap()
    XCTAssertTrue(app.buttons["people.close"].waitForNonExistence(timeout: 5))

    let end = app.buttons["post.end"]
    for step in 1...20 where !(end.exists && end.isHittable) {
      detail.swipeUp(velocity: .slow)
      try check(app, at: "replies-\(step)", look)
    }
    XCTAssertTrue(end.label.contains("応答のないリレーがあります"))
  }
}

/// The rows, their menus, the emoji to react with and the page that says how a post went out.
extension JapaneseUITests {
  @MainActor
  func testHowAPostWentOutSpeaksJapanese() throws {
    for look in [
      Look(name: "default"), Look(name: "large", appearance: .dark, size: "UICTContentSizeCategoryAccessibilityL"),
    ] {
      let app = launch("account-writer-rows", look)
      let more = app.buttons["row.action.more"].firstMatch
      XCTAssertTrue(more.waitForExistence(timeout: 10))
      let name = app.buttons["row.name"].firstMatch
      let old = expectation(for: NSPredicate(format: "label MATCHES '.*[0-9]+秒前.*'"), evaluatedWith: name)
      XCTAssertEqual(XCTWaiter.wait(for: [old], timeout: 10), .completed, name.label)
      XCTAssertTrue(name.label.contains("NIP-05アドレスはこのアカウントを指しています"), name.label)
      try check(app, at: "rows", look)

      app.buttons["row.action.react"].firstMatch.press(forDuration: 1)
      let choose = app.buttons["絵文字を選ぶ"]
      XCTAssertTrue(choose.waitForExistence(timeout: 5))
      try check(app, at: "rows-heart", look)
      choose.tap()
      XCTAssertTrue(app.buttons["emoji.close"].waitForExistence(timeout: 5))
      try check(app, at: "rows-emoji", look)
      app.buttons["emoji.close"].tap()
      XCTAssertTrue(app.buttons["emoji.close"].waitForNonExistence(timeout: 5))

      more.tap()
      XCTAssertTrue(app.buttons["リレー"].waitForExistence(timeout: 5))
      try check(app, at: "rows-menu", look)
      app.buttons["リレー"].tap()
      let ask = app.buttons["postRelays.check"]
      try relays(app, at: "relays-theirs", look)
      ask.tap()
      XCTAssertTrue(app.buttons["投稿の有無を確認"].waitForExistence(timeout: 10))
      try relays(app, at: "relays-checked", look)
      app.buttons["postRelays.done"].tap()
      XCTAssertTrue(ask.waitForNonExistence(timeout: 5))

      let own = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "Rows: a post of the account's own."))
      let button = own.firstMatch.buttons["row.action.more"]
      try reach(button, in: app)
      button.tap()
      app.buttons["リレー（3件中1件）"].tap()
      try relays(app, at: "relays-own", look)
      app.terminate()
    }
  }

  /// The page from top to bottom.
  @MainActor
  private func relays(_ app: XCUIApplication, at screen: String, _ look: Look) throws {
    let ask = app.buttons["postRelays.check"]
    XCTAssertTrue(app.buttons["postRelays.done"].waitForExistence(timeout: 5))
    for step in 1...8 {
      try check(app, at: "\(screen)-\(step)", look)
      if ask.exists, ask.isHittable { return }
      app.swipeUp(velocity: .slow)
    }
    XCTFail("no button to ask the relays")
  }
}
