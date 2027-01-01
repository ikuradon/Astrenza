import XCTest

/// A post's detail on the synthetic fixture (`-AstrenzaAccountFixture account`, debug builds): opened from Home, its
/// conversation around it, another post opened from there, and back. No network; synthetic posts only.
final class PostDetailUITests: XCTestCase {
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
  private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  private func launch(size: String? = nil, appearance: XCUIDevice.Appearance = .light) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account"]
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    return app
  }

  /// Scrolls Home down, slowly and by its edge, until `element` is wholly between the bar and the button that opens the
  /// composer, which would take a tap meant for what lies under it.
  @MainActor
  private func show(_ element: XCUIElement, in app: XCUIApplication) {
    let home = app.descendants(matching: .any)["timeline.list"]
    let bar = app.navigationBars.firstMatch.frame.maxY
    let tabs = app.buttons["home.compose"].frame.minY - 10
    for _ in 0..<20 {
      if element.exists, element.frame.minY > bar, element.frame.maxY < tabs { return }
      home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7)).press(
        forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.45)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    XCTFail("\(element) never showed")
  }

  /// A folded text opens its post in full, with one action bar; a link in it takes its own tap there.
  @MainActor
  func testALongTextOpensInFull() {
    let app = launch()
    let more = app.staticTexts["Read more"].firstMatch
    show(more, in: app)
    let last = "Paragraph 14 of a long fixture note"
    more.tap()
    let post = app.descendants(matching: .any)["post.opened"]
    XCTAssertTrue(post.waitForExistence(timeout: 10), "no post opened")
    let end = post.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", last)).firstMatch
    XCTAssertTrue(end.waitForExistence(timeout: 5))
    XCTAssertTrue(post.staticTexts["Read more"].waitForNonExistence(timeout: 5))
    XCTAssertEqual(post.buttons.matching(NSPredicate(format: "label == 'Reply'")).count, 1)
    sleep(1)
    attach(app, "long-post")
  }

  @MainActor
  func testAPersonNamedInTheOpenedPostOpensTheirProfile() {
    let app = launch()
    let text = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Thanks @'")).firstMatch
    show(text, in: app)
    // The end of the last line, beside the links.
    text.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.95)).tap()
    let post = app.descendants(matching: .any)["post.opened"]
    XCTAssertTrue(post.waitForExistence(timeout: 10), "no post opened")
    sleep(1)
    attach(app, "links-post")
    let name = app.links["@Example Author 5"].firstMatch
    XCTAssertTrue(name.waitForExistence(timeout: 5), "the opened post has no link")
    name.tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
  }

  /// A picture without a tap of its own beside it: an empty place of the post opens it, a tap on an action button does
  /// not.
  @MainActor
  func testAnEmptyPlaceOfAPostOpensItAndItsActionButtonsDoNot() {
    let app = launch()
    let media = app.buttons["row.media"].firstMatch
    show(media, in: app)
    // This account is read-only, which the zap says.
    let zap = app.buttons.matching(NSPredicate(format: "label == 'Zap'")).firstMatch
    zap.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    let alert = app.alerts["Read-only account"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.buttons["OK"].tap()
    let post = app.descendants(matching: .any)["post.opened"]
    XCTAssertFalse(post.waitForExistence(timeout: 2), "an action button opened the post")
    // Under the avatar, left of the picture.
    media.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: -30, dy: 60)).tap()
    XCTAssertTrue(post.waitForExistence(timeout: 10), "no post opened")
  }

  /// The replies far below: each says whom it answers where the row above it is not that post, a missing one has a place,
  /// and the row at the end asks the relay again that did not answer.
  @MainActor
  func testTheRepliesReadAsATreeToTheirEnd() {
    readReplies(in: launch(), "tree")
  }

  @MainActor
  func testTheTreeInTheDarkAndWithLargeText() {
    readReplies(in: launch(appearance: .dark), "tree-dark")
    readReplies(in: launch(size: "UICTContentSizeCategoryAccessibilityL"), "tree-large")
  }

  @MainActor
  private func readReplies(in app: XCUIApplication, _ name: String) {
    let quoted = app.descendants(matching: .any)["timeline.list"].buttons.matching(identifier: "row.quote.note")
      .firstMatch
    show(quoted, in: app)
    quoted.tap()
    let detail = app.descendants(matching: .any)["post.detail"]
    XCTAssertTrue(detail.waitForExistence(timeout: 10), "no post opened")
    // The opened post names whom it answers.
    let answered = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Replying to Example Guest 125'"))
    XCTAssertTrue(answered.firstMatch.waitForExistence(timeout: 5))
    let again = app.buttons["post.end"]
    for step in 0..<12 where !(again.exists && again.isHittable) {
      attach(app, "\(name)-\(step)")
      detail.swipeUp(velocity: .slow)
      sleep(1)
    }
    XCTAssertTrue(
      app.descendants(matching: .any)["post.missing"].firstMatch.waitForExistence(timeout: 5),
      "no place for the missing post")
    attach(app, "\(name)-end")
    XCTAssertTrue(again.label.contains("Try again"))
    again.tap()
    XCTAssertTrue(again.waitForNonExistence(timeout: 5), "the relay was not asked again")
  }

  @MainActor
  func testAPostOpensFromHomeWithItsConversationAndGoesBack() throws {
    let app = launch()
    let home = app.descendants(matching: .any)["timeline.list"]
    // The quote card draws the fixture note a conversation is around.
    let quoted = home.buttons.matching(identifier: "row.quote.note").firstMatch
    show(quoted, in: app)
    let before = quoted.frame.minY
    attach(app, "home")
    quoted.tap()

    // It opens at the top edge, the post it answers above it, the first reply below.
    let post = app.descendants(matching: .any)["post.opened"]
    XCTAssertTrue(post.waitForExistence(timeout: 10), "no post opened")
    sleep(1)
    attach(app, "post")
    XCTAssertEqual(post.frame.minY, app.navigationBars.firstMatch.frame.maxY, accuracy: 2, "the post is not on top")
    XCTAssertTrue(app.descendants(matching: .any)["post.date"].waitForExistence(timeout: 5))
    let detail = app.descendants(matching: .any)["post.detail"]
    detail.swipeDown(velocity: .slow)
    XCTAssertTrue(element(app, containing: "A synthetic question that starts").isHittable, "no parent above the post")
    attach(app, "post-parents")
    detail.swipeUp(velocity: .slow)

    // A reply opens its own detail, with all of its text.
    let reply = element(app, containing: "A long synthetic reply")
    XCTAssertTrue(reply.waitForExistence(timeout: 5))
    reply.tap()
    let inFull = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == 'post.opened'")
    ).allElementsBoundByIndex.last { $0.isHittable }
    XCTAssertNotNil(inFull)
    sleep(1)
    attach(app, "reply")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    sleep(1)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(home.waitForExistence(timeout: 10))
    XCTAssertEqual(quoted.frame.minY, before, accuracy: 1, "Home moved")
  }
}
