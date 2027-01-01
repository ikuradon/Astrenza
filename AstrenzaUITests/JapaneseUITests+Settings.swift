import XCTest

/// The settings, then each of their pages, from top to bottom.
extension JapaneseUITests {
  @MainActor
  func testTheSettingsSpeakJapanese() throws {
    try walkTheSettings(Look(name: "default"))
  }

  @MainActor
  func testTheSettingsSpeakJapaneseAtAnAccessibilitySize() throws {
    try walkTheSettings(Look(name: "large", appearance: .dark, size: "UICTContentSizeCategoryAccessibilityL"))
  }

  @MainActor
  private func walkTheSettings(_ look: Look) throws {
    let app = launch("account-writer-messages", look)
    XCTAssertTrue(app.buttons["home.accounts"].waitForExistence(timeout: 10))
    app.buttons["home.accounts"].tap()
    XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 5))
    try check(app, at: "accounts", look)
    app.buttons["home.settings"].tap()
    XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 10))
    try check(app, at: "settings", look)
    app.swipeUp()
    try check(app, at: "settings-below", look)
    let pages = [
      "account", "signing", "ownRelays", "messageRelays", "reading", "mutes", "timelines", "emoji", "mediaServer",
      "pictureServer", "zaps", "display", "appIcon", "tabs", "alerts", "writing", "gestures", "links",
      "storage", "dataUse", "advanced", "diagnostics", "about", "licences", "farSide", "farSide.loading",
      "farSide.pull", "farSide.heart", "farSideFound", "farSideStarts",
    ]
    try app.walkSettings(pages) { page in
      try check(app, at: "settings-\(page)", look)
      for part in 1...(page == "reading" ? 4 : 1) {
        app.swipeUp()
        try check(app, at: "settings-\(page)-below-\(part)", look)
      }
      if page == "dataUse" { try countedRelay(app, look) }
      if page == "timelines" {
        app.buttons["timelines.add"].tap()
        XCTAssertTrue(app.navigationBars["新しいタイムライン"].waitForExistence(timeout: 5))
        back(app)
      }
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
}
