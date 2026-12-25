import XCTest

/// The steps the home UI tests share: launching a fixture, finding a post by its text, screenshots, and where the list's
/// rows and posts are.
extension HomeTimelineUITests {
  @MainActor
  func launch(_ fixture: String) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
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

  /// The top of the list's highest row.
  @MainActor
  func topRowY(_ list: XCUIElement) -> CGFloat {
    list.cells.allElementsBoundByIndex.map(\.frame.minY).min() ?? .infinity
  }

  /// Taps the pill, which must go to the newest post, resting where the top row rested before the pull (`restingTop`),
  /// and leave nothing unread: the posts are in the list, not only counted (a post still held keeps the jump waiting
  /// too).
  @MainActor
  func tapPill(_ app: XCUIApplication, _ list: XCUIElement, restingTop: CGFloat) {
    let pill = app.descendants(matching: .any)["timeline.unreadPill"]
    pill.tap()
    let newPost = element(app, containing: "Synthetic note 1003")
    XCTAssertTrue(newPost.waitForExistence(timeout: 5), "the pill's tap did not show the newest post")
    let settled = Date().addingTimeInterval(5)
    while Date() < settled && abs(topRowY(list) - restingTop) > 1 { usleep(100_000) }
    XCTAssertEqual(topRowY(list), restingTop, accuracy: 1, "the newest post does not rest where the top row did")
    XCTAssertTrue(pill.waitForNonExistence(timeout: 2), "posts stay unread at the newest post")
  }

  /// The topmost post wholly in the list: its "Synthetic note N:" and the top of its text.
  @MainActor
  func topPost(_ list: XCUIElement) -> (prefix: String, minY: CGFloat)? {
    let texts = list.descendants(matching: .staticText)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Synthetic note ")).allElementsBoundByIndex
    let frame = list.frame
    let inside = texts.map { ($0.label, $0.frame) }.filter { $0.1.minY >= frame.minY + 1 && $0.1.maxY <= frame.maxY }
    guard let top = inside.min(by: { $0.1.minY < $1.1.minY }), let colon = top.0.firstIndex(of: ":") else { return nil }
    return (String(top.0[...colon]), top.1.minY)
  }
}
