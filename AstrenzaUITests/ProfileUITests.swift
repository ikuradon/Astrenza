import XCTest

/// Profiles on the synthetic fixture (`-AstrenzaAccountFixture account`, debug builds; decision 0002, "Profiles"): a
/// row's name opens its author's profile, which keeps its place across tabs, and coming back leaves Home's post being
/// read where it was; the Profile tab shows the account's own profile, its two lists, and keeps its place too. No
/// network; synthetic posts only.
final class ProfileUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func launch() -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    app.launch()
    return app
  }

  @MainActor
  func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// The list on screen (a pushed profile's list is the topmost one).
  @MainActor
  func list(_ app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "timeline.list").allElementsBoundByIndex
      .last { $0.isHittable } ?? app.descendants(matching: .any)["timeline.list"]
  }

  /// The topmost post wholly in `list` whose text begins with `prefix`: its label up to the colon (or the whole label)
  /// and the top of its text.
  @MainActor
  func topPost(_ list: XCUIElement, prefix: String = "Synthetic note ") -> (prefix: String, minY: CGFloat)? {
    let texts = list.descendants(matching: .staticText)
      .matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).allElementsBoundByIndex
    let frame = list.frame
    let inside = texts.map { ($0.label, $0.frame) }.filter { $0.1.minY >= frame.minY + 1 && $0.1.maxY <= frame.maxY }
    guard let top = inside.min(by: { $0.1.minY < $1.1.minY }) else { return nil }
    let label = top.0.firstIndex(of: ":").map { String(top.0[...$0]) } ?? top.0
    return (label, top.1.minY)
  }

  /// The text `topPost` measured, once more: what else contains it, as the line that says what is answered does, begins
  /// higher up.
  @MainActor
  func text(_ app: XCUIApplication, beginning prefix: String) -> XCUIElement {
    app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
  }

  /// Home's post being read, a row's name tapped (its author's profile pushed), the profile's list scrolled, and back:
  /// the post is at the same place within 1 pt, twice. The first time another tab is shown in between.
  @MainActor
  func testOpeningAProfileFromHomeAndComingBackKeepsTheReadingPosition() throws {
    let app = launch()
    let home = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(home.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    home.swipeUp(velocity: .slow)
    home.swipeUp(velocity: .slow)
    sleep(2)
    let read = try XCTUnwrap(topPost(home), "no post wholly in the list")
    attach(app, "home-before")
    for round in 1...2 {
      // A name between the bars: one under the navigation bar counts as hittable, but the bar takes the tap. Somebody's
      // with a profile, which the writer of the reposted note has not.
      let top = app.navigationBars.firstMatch.frame.maxY
      let bottom = app.tabBars.firstMatch.frame.minY
      let names = home.buttons.matching(identifier: "row.name")
        .matching(NSPredicate(format: "label CONTAINS 'Example Author'"))
      let name = names.allElementsBoundByIndex.first {
        $0.frame.minY > top + 4 && $0.frame.maxY < bottom - 4
      }
      try XCTUnwrap(name, "round \(round): no row's name to tap").tap()
      let header = app.descendants(matching: .any)["profile.header"]
      XCTAssertTrue(header.waitForExistence(timeout: 10), "round \(round): no profile opened")
      XCTAssertTrue(element(app, containing: "Example Author").waitForExistence(timeout: 5))
      attach(app, "profile-\(round)")
      if round == 1 { try showAnotherTabAndComeBack(app) } else { list(app).swipeUp(velocity: .slow) }
      app.navigationBars.buttons.element(boundBy: 0).tap()
      XCTAssertTrue(home.waitForExistence(timeout: 10))
      let shown = text(app, beginning: read.prefix)
      XCTAssertTrue(shown.waitForExistence(timeout: 5), "round \(round): \(read.prefix) is gone")
      XCTAssertEqual(shown.frame.minY, read.minY, accuracy: 1, "round \(round): \(read.prefix) moved")
    }
    attach(app, "home-after")
  }

  /// The pushed profile with its bio open, scrolled, then another tab and back: the post being read stays within 1 pt
  /// and the bio stays open (the pushed screen's model and run live with the tabs, not with the screen).
  @MainActor
  private func showAnotherTabAndComeBack(_ app: XCUIApplication) throws {
    let (more, less) = (app.buttons["profile.more"], app.buttons["profile.less"])
    XCTAssertTrue(more.waitForExistence(timeout: 10), "no \"more\" for a bio of six lines")
    more.tap()
    XCTAssertTrue(less.waitForExistence(timeout: 5))
    list(app).swipeUp(velocity: .slow)
    sleep(2)
    let read = try XCTUnwrap(topPost(list(app)), "no post wholly in the profile's list")
    attach(app, "pushed-before")
    app.tabBars.buttons["Mentions"].tap()
    XCTAssertTrue(app.navigationBars["Mentions"].waitForExistence(timeout: 10))
    app.tabBars.buttons["Home"].tap()
    XCTAssertTrue(text(app, beginning: read.prefix).waitForExistence(timeout: 5), "\(read.prefix) is gone")
    // Not that text's place: a pinned post is in the list twice.
    let shown = try XCTUnwrap(topPost(list(app)))
    XCTAssertEqual(shown.prefix, read.prefix)
    XCTAssertEqual(shown.minY, read.minY, accuracy: 1, "\(read.prefix) moved in the profile")
    attach(app, "pushed-after")
    for _ in 0..<2 where !less.exists { list(app).swipeDown(velocity: .slow) }
    XCTAssertTrue(less.waitForExistence(timeout: 5), "the open bio closed")
    XCTAssertTrue(more.waitForNonExistence(timeout: 5))
  }

  /// The Profile tab is the last of the five and shows the account's profile: its name, its posts without replies, and
  /// with replies on the other tab. Another tab and back, or the settings from its gear, keep the post being read in
  /// place.
  @MainActor
  func testTheProfileTabShowsTheAccountsProfileAndKeepsItsPlace() throws {
    let app = launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    let tabs = app.tabBars.buttons.allElementsBoundByIndex.map(\.label)
    XCTAssertEqual(tabs, ["Home", "Mentions", "Messages", "Search", "Profile"])
    app.tabBars.buttons["Profile"].tap()
    let header = app.descendants(matching: .any)["profile.header"]
    XCTAssertTrue(header.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Example Reader").waitForExistence(timeout: 10))
    let posts = list(app)
    XCTAssertTrue(element(app, containing: "Synthetic note 3058").waitForExistence(timeout: 10))
    XCTAssertTrue(
      element(app, containing: "Synthetic reply").waitForNonExistence(timeout: 5), "a reply shows under Posts")
    attach(app, "profile-posts")

    app.descendants(matching: .any)["profile.tab.replies"].tap()
    XCTAssertTrue(element(app, containing: "Synthetic reply 59").waitForExistence(timeout: 10))
    attach(app, "profile-replies")

    let replies = list(app)
    replies.swipeUp(velocity: .slow)
    sleep(2)
    let read = try XCTUnwrap(topPost(replies, prefix: "Synthetic "), "no post wholly in the profile's list")
    for round in 1...2 {
      app.tabBars.buttons["Mentions"].tap()
      XCTAssertTrue(app.navigationBars["Mentions"].waitForExistence(timeout: 10))
      app.tabBars.buttons["Profile"].tap()
      let shown = text(app, beginning: read.prefix)
      XCTAssertTrue(shown.waitForExistence(timeout: 5), "round \(round): \(read.prefix) is gone")
      XCTAssertEqual(shown.frame.minY, read.minY, accuracy: 1, "round \(round): \(read.prefix) moved")
    }
    app.buttons["profile.settings"].tap()
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
    app.closeSettings()
    XCTAssertEqual(text(app, beginning: read.prefix).frame.minY, read.minY, accuracy: 1)
    XCTAssertTrue(posts.exists || replies.exists)
  }
}
