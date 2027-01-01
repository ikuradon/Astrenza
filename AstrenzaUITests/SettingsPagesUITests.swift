import XCTest

/// The settings' first page and what stands on it (docs/spec.md, "Settings") with two synthetic accounts on the device.
/// No network. Each page is attached as a screenshot.
final class SettingsPagesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testThePages() {
    walk(XCUIApplication.inEnglish(), named: "light", scrolls: false)
  }

  @MainActor
  func testThePagesInTheDarkAtALargeTextSize() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    walk(app, named: "dark-large", in: .dark)
  }

  @MainActor
  func testThePagesInJapanese() {
    walk(XCUIApplication.inJapanese(), named: "ja")
  }

  /// How many relays are read is not limited until the user wants it, and then starts at the usual numbers.
  @MainActor
  func testTheRelaysAreLimited() {
    limitTheRelays(XCUIApplication.inEnglish(), named: "light")
  }

  @MainActor
  func testTheRelaysAreLimitedInTheDarkAtALargeTextSize() {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    limitTheRelays(app, named: "dark-large", in: .dark)
  }

  @MainActor
  func testTheRelaysAreLimitedInJapanese() {
    limitTheRelays(XCUIApplication.inJapanese(), named: "ja")
  }

  /// The accounts are dragged into order, which Home's menu shows too, and another one is shown from its page.
  @MainActor
  func testTheAccountsArePutInOrderAndShown() {
    let app = XCUIApplication.inEnglish()
    launch(app)
    app.openSettings()
    let accounts = app.buttons.matching(identifier: "settings.account")
    let labels = accounts.allElementsBoundByIndex.map(\.label)
    XCTAssertEqual(labels.count, 2)
    app.buttons["settings.edit"].tap()
    let handles = app.cells.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
    XCTAssertTrue(handles.element(boundBy: 1).waitForExistence(timeout: 5))
    XCTAssertEqual(handles.count, 2)
    attach(app, "settings-accounts-edited")
    handles.element(boundBy: 1).press(
      forDuration: 0.6, thenDragTo: handles.element(boundBy: 0), withVelocity: .slow, thenHoldForDuration: 1)
    app.buttons["settings.edit"].tap()
    XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
    XCTAssertEqual(accounts.allElementsBoundByIndex.map(\.label), labels.reversed())
    attach(app, "settings-accounts-reordered")

    accounts.element(boundBy: 0).tap()
    let show = app.buttons["settings.showAccount"]
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    let title = app.navigationBars.firstMatch.identifier
    show.tap()
    XCTAssertTrue(show.waitForNonExistence(timeout: 10))
    let picture = app.buttons["home.accounts"]
    XCTAssertTrue(picture.waitForExistence(timeout: 10))
    XCTAssertTrue((picture.value as? String ?? "").contains(title), "\(title) is not shown")
  }

  /// The account's lists are on the page of its timelines too, and back leads through the pages above. The lists are
  /// public, so the row that leads there does not stand over the line that says "only on this device".
  @MainActor
  func testTheListsOpenFromTheTimelines() {
    let app = XCUIApplication.inEnglish()
    launch(app, "account-writer")
    app.openSettings("account")
    let onlyHere = app.staticTexts["Only for this account, and only on this device."]
    let timelines = app.buttons["settings.timelines"]
    for _ in 0..<4 where !(onlyHere.exists && timelines.exists) { app.swipeUp(velocity: .slow) }
    XCTAssertLessThan(onlyHere.frame.maxY, timelines.frame.minY)
    attach(app, "settings-account-of-a-writer")
    app.backToSettings()
    app.openSettings("timelines")
    attach(app, "settings-timelines-of-a-writer")
    let lists = app.buttons["timelines.lists"]
    lists.tap()
    let list = app.buttons.matching(identifier: "lists.list").matching(NSPredicate(format: "label CONTAINS 'Walkers'"))
      .firstMatch
    XCTAssertTrue(list.waitForExistence(timeout: 5))
    attach(app, "settings-lists")
    list.tap()
    let person = app.descendants(matching: .any)["list.person"].firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(person.waitForNonExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(lists.waitForExistence(timeout: 5))
    app.closeSettings()
  }

  @MainActor
  private func launch(_ app: XCUIApplication, _ fixture: String = "account-two") {
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    app.launch()
    XCTAssertTrue(app.buttons["home.accounts"].waitForExistence(timeout: 10))
  }

  /// `scrolls`: shows what is further down on each page too.
  @MainActor
  private func walk(
    _ app: XCUIApplication, named name: String, in appearance: XCUIDevice.Appearance = .light, scrolls: Bool = true
  ) {
    XCUIDevice.shared.appearance = appearance
    launch(app)
    app.openSettings()
    attach(app, "settings-\(name)")
    app.buttons.matching(identifier: "settings.account").element(boundBy: 1).tap()
    XCTAssertTrue(app.buttons["settings.showAccount"].waitForExistence(timeout: 5))
    attach(app, "settings-\(name)-another-account")
    app.backToSettings()
    let pages = [
      "account", "signing", "reading", "mutes", "timelines", "display", "writing", "gestures", "links", "advanced",
      "about",
    ]
    app.walkSettings(pages) { page in
      attach(app, "settings-\(name)-\(page)")
      guard scrolls else { return }
      app.swipeUp()
      attach(app, "settings-\(name)-\(page)-below")
    }
    // The first page is at its end now.
    let first = app.buttons["settings.account"].firstMatch
    for part in 1...6 where !(first.exists && first.isHittable) {
      attach(app, "settings-\(name)-\(part)")
      app.swipeDown()
    }
    app.closeSettings()
  }

  @MainActor
  private func limitTheRelays(
    _ app: XCUIApplication, named name: String, in appearance: XCUIDevice.Appearance = .light
  ) {
    XCUIDevice.shared.appearance = appearance
    launch(app)
    app.openSettings("reading")
    let named = app.switches["settings.asksNamedRelays"].firstMatch
    XCTAssertTrue(named.waitForExistence(timeout: 5))
    XCTAssertEqual(named.value as? String, "1")
    attach(app, "settings-\(name)-reading")
    let limit = app.switches["settings.limitsRelays"].firstMatch
    for _ in 0..<4 where !(limit.exists && limit.isHittable) { app.swipeUp(velocity: .slow) }
    XCTAssertEqual(limit.value as? String, "0")
    XCTAssertTrue(app.steppers["settings.outboxBudget"].waitForNonExistence(timeout: 5))
    attach(app, "settings-\(name)-relays-unlimited")
    app.swipeUp(velocity: .slow)
    attach(app, "settings-\(name)-relays-unlimited-below")
    app.swipeDown(velocity: .slow)
    app.turn("settings.limitsRelays")
    for (stepper, number) in [("settings.outboxBudget", "20"), ("settings.mobileDataBudget", "8")] {
      XCTAssertTrue(app.steppers[stepper].waitForExistence(timeout: 5))
      let value = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value == %@", number, number))
      XCTAssertTrue(value.firstMatch.waitForExistence(timeout: 5), "\(stepper) does not start at \(number)")
    }
    XCTAssertTrue(app.buttons["settings.save"].isEnabled)
    attach(app, "settings-\(name)-relays-limited")
    app.swipeUp(velocity: .slow)
    attach(app, "settings-\(name)-relays-limited-below")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
