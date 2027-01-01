import XCTest

/// How a post went out (docs/spec.md, "How a post went out") on a synthetic account that writes: the ring around the
/// menu button, and the page with every relay. The fixture's relays answer two seconds apart. No network.
final class PostRelaysUITests: XCTestCase {
  private static let theirs = "Rows: a new post."
  private static let own = "Rows: a post of the account's own."

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(size: String? = nil, _ appearance: XCUIDevice.Appearance = .light) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-rows"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    XCUIDevice.shared.appearance = appearance
    addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    app.launch()
    XCTAssertTrue(row(app, Self.theirs).waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// Somebody else's post, in the list and in its detail: asked for, then sent on to the relay that lacks it and to one
  /// picked by hand. Nothing of its row moves meanwhile.
  @MainActor
  func testAPostIsSentOnAndTheRingCounts() {
    for name in ["light", "dark"] {
      let app = launch(name == "dark" ? .dark : .light)
      var post = row(app, Self.theirs)
      if name == "dark" {
        app.staticTexts[Self.theirs].firstMatch.tap()
        post = app.descendants(matching: .any)["post.opened"]
        XCTAssertTrue(post.waitForExistence(timeout: 5))
      }
      let more = post.buttons["row.action.more"]
      let (height, place) = (post.frame.height, more.frame)
      XCTAssertEqual(more.value as? String ?? "", "", "nothing is known yet, and the button says something")
      more.tap()
      app.buttons["Relays"].tap()
      let check = app.buttons["postRelays.check"]
      XCTAssertTrue(check.waitForExistence(timeout: 5))
      let count = app.staticTexts["1 relay has this post"]
      XCTAssertTrue(count.waitForExistence(timeout: 5), "two of the three were not asked")
      attach(app, "relays-theirs-\(name)")
      check.tap()
      // The words beside the planet do not say it, so VoiceOver has to.
      let asked = app.descendants(matching: .any).matching(
        NSPredicate(format: "identifier == 'postRelays.relay' AND label CONTAINS 'Loading'")
      ).firstMatch
      XCTAssertTrue(asked.waitForExistence(timeout: 5))
      let lacks = app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS 'Does not have the post'")
      ).firstMatch
      XCTAssertTrue(lacks.waitForExistence(timeout: 10))
      XCTAssertTrue(app.buttons["Check"].waitForExistence(timeout: 10))
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'No answer'")).firstMatch.tap()
      attach(app, "relays-checked-\(name)")
      app.buttons["postRelays.broadcast"].tap()
      app.buttons["postRelays.done"].tap()
      for taken in 1...2 {
        waitFor(more, "\(taken) of 2 relays")
        attach(app, "ring-\(taken)-\(name)")
        XCTAssertEqual(post.frame.height, height)
        XCTAssertEqual(more.frame, place)
      }
      sleep(2)
      attach(app, "ring-after-\(name)")
      app.terminate()
    }
  }

  /// The check stands for a moment only: an expectation would look too seldom.
  @MainActor
  private func waitFor(_ more: XCUIElement, _ value: String) {
    let end = Date.now.addingTimeInterval(10)
    while more.value as? String != value {
      if Date.now > end { return XCTFail("the ring never said \(value)") }
      usleep(100_000)
    }
  }

  /// The account's own posts: one that a relay refused earlier, and a new one while it goes out.
  @MainActor
  func testAnOwnPostShowsWhoTookItAndWhy() {
    for name in ["light", "XL"] {
      let app = launch(size: name == "XL" ? "UICTContentSizeCategoryAccessibilityXL" : nil)
      app.buttons["home.compose"].tap()
      let text = app.descendants(matching: .any)["composer.text"]
      XCTAssertTrue(text.waitForExistence(timeout: 5))
      text.tap()
      text.typeText("Relays: a post that goes out.")
      app.buttons["composer.post"].tap()
      let new = row(app, "Relays: a post that goes out.")
      XCTAssertTrue(new.waitForExistence(timeout: 5))
      attach(app, "ring-own-\(name)")
      let more = new.buttons["row.action.more"]
      let ended = expectation(for: NSPredicate(format: "value == '2 of 3 relays'"), evaluatedWith: more)
      XCTAssertEqual(XCTWaiter.wait(for: [ended], timeout: 10), .completed)
      sleep(2)
      attach(app, "ring-partly-\(name)")
      more.tap()
      let entry = app.buttons["Relays, 2 of 3"]
      XCTAssertTrue(entry.waitForExistence(timeout: 5))
      attach(app, "menu-relays-\(name)")
      entry.tap()
      XCTAssertTrue(app.buttons["postRelays.done"].waitForExistence(timeout: 5))
      let reason = app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS 'only members may write'")
      ).firstMatch
      attach(app, "relays-own-\(name)")
      for _ in 0..<4 where !reason.exists { app.swipeUp() }
      XCTAssertTrue(reason.waitForExistence(timeout: 5))
      let retry = app.buttons["postRelays.retry"]
      for _ in 0..<4 where !retry.exists || !retry.isHittable { app.swipeUp() }
      retry.tap()
      XCTAssertTrue(retry.waitForNonExistence(timeout: 10), "the relay is asked again")
      attach(app, "relays-all-\(name)")
      app.buttons["postRelays.done"].tap()
      app.terminate()
    }
  }

  /// A relay that takes a few posts a minute: the post waits for it, and nothing says that something went wrong.
  @MainActor
  func testARelayThatTakesNoMoreForNowSaysSo() {
    for (name, app) in [("light", XCUIApplication.inEnglish()), ("japanese-large", .inJapanese())] {
      let isLarge = name != "light"
      app.launchArguments += ["-AstrenzaAccountFixture", "account-writer-rows"]
      if isLarge {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
      }
      XCUIDevice.shared.appearance = isLarge ? .dark : .light
      addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
      app.launch()
      XCTAssertTrue(row(app, Self.theirs).waitForExistence(timeout: 10))
      app.buttons["home.compose"].tap()
      let text = app.descendants(matching: .any)["composer.text"]
      XCTAssertTrue(text.waitForExistence(timeout: 5))
      text.tap()
      text.typeText("A slow relay.")
      let post = app.buttons["composer.post"]
      post.tap()
      // The keyboard goes while the test types. The touch that brings it back lifts the button away from under itself.
      if !text.waitForNonExistence(timeout: 2) { post.tap() }
      let new = row(app, "A slow relay.")
      XCTAssertTrue(new.waitForExistence(timeout: 5))
      new.buttons["row.action.more"].tap()
      let entry = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Relays' OR label BEGINSWITH 'リレー'"))
        .firstMatch
      XCTAssertTrue(entry.waitForExistence(timeout: 5))
      entry.tap()
      let limited = app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@", isLarge ? "今は" : "Takes no more for the moment")
      ).firstMatch
      XCTAssertTrue(limited.waitForExistence(timeout: 5))
      attach(app, "relays-limited-\(name)")
      app.terminate()
    }
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
