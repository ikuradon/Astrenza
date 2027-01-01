import XCTest

/// What a profile's lists show besides its posts, and posts whose content warning is open from the start
/// (docs/spec.md, "Profile" and "A post in a list"), on the synthetic account. No network.
final class ProfileListsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testMediaAndRepostsAreListsOfTheirOwn() {
    let app = launch(XCUIApplication.inEnglish())
    open(profileOf: "Example Author 3", in: app)
    let picture = cell("Synthetic picture", in: app)
    let note = cell("Synthetic note", in: app)
    XCTAssertTrue(picture.waitForExistence(timeout: 10))
    XCTAssertTrue(note.waitForExistence(timeout: 5))
    app.buttons["profile.tab.media"].tap()
    XCTAssertTrue(note.waitForNonExistence(timeout: 5))
    XCTAssertTrue(picture.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["profile.tab.media"].isSelected)
    attach("profile-media")
    app.navigationBars.buttons.firstMatch.tap()

    open(profileOf: "Example Author 9", in: app)
    XCTAssertTrue(note.waitForExistence(timeout: 10))
    app.buttons["profile.tab.reposts"].tap()
    XCTAssertTrue(cell("A reposted fixture note", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(note.waitForNonExistence(timeout: 5))
    attach("profile-reposts")
  }

  /// With a very large text the names of the lists do not fit beside each other: they stand in more than one line.
  @MainActor
  func testTheListsNamesInJapaneseInTheDarkAndWithLargeText() {
    addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    XCUIDevice.shared.appearance = .dark
    let app = launch(XCUIApplication.inJapanese())
    open(profileOf: "Example Author 3", in: app)
    app.buttons["profile.tab.media"].tap()
    attach("profile-media-japanese-dark")
    app.terminate()
    let large = XCUIApplication.inJapanese()
    large.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    _ = launch(large)
    open(profileOf: "Example Author 3", in: large)
    attach("profile-tabs-large")
    let last = large.buttons["profile.tab.reposts"]
    XCTAssertGreaterThan(last.frame.minY, large.buttons["profile.tab.posts"].frame.minY)
    show(last, in: large)
    last.tap()
    XCTAssertTrue(last.isSelected)
    attach("profile-tabs-large-last")
  }

  /// The switch counts for what a list takes from then on: Home's covered post stays as it is, and the same post in its
  /// author's profile, opened after it, is open below the words of the warning.
  @MainActor
  func testAWarningIsOpenInTheListsOpenedAfterTheSwitch() {
    let app = launch(XCUIApplication.inEnglish())
    let cover = app.buttons["row.reveal"].firstMatch
    show(cover, in: app)
    app.openSettings("display")
    app.turn("settings.opensWarnings")
    app.swipeUp()
    attach("display-opens-warnings")
    app.closeSettings()
    XCTAssertTrue(cover.exists, "a post on the screen opened by itself")
    open(profileOf: "Example Author 8", in: app)
    let words = app.descendants(matching: .any)["row.warning"].firstMatch
    XCTAssertTrue(words.waitForExistence(timeout: 10))
    XCTAssertEqual(words.label, "Content warning: the end of a story")
    XCTAssertTrue(cell("The fixture note under the content warning.", in: app).waitForExistence(timeout: 5))
    show(words, in: app)
    attach("warning-open-in-a-profile")
    // On its first words: the link further on opens its page.
    cell("The fixture note under the content warning.", in: app).buttons.matching(identifier: "row.text").firstMatch
      .coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap()
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 10))
    attach("warning-open-in-a-post")
  }

  @MainActor
  private func launch(_ app: XCUIApplication) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func cell(_ text: String, in app: XCUIApplication) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  private func open(profileOf name: String, in app: XCUIApplication) {
    let author = app.buttons.matching(identifier: "row.name")
      .matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    show(author, in: app)
    author.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
  }

  /// Scrolls the list down until `element` is wholly between the bars.
  @MainActor
  private func show(_ element: XCUIElement, in app: XCUIApplication) {
    let top = app.navigationBars.firstMatch.frame.maxY
    let bottom = app.tabBars.firstMatch.frame.minY - 10
    let window = app.windows.firstMatch
    for _ in 0..<15 {
      if element.exists, element.frame.minY > top, element.frame.maxY < bottom { return }
      window.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7)).press(
        forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.45)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    XCTFail("\(element) never showed")
  }

  @MainActor
  private func attach(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
