import XCTest

/// The buttons under a post (docs/spec.md, "Writing") on the synthetic accounts that write (`account-writer`, and
/// `account-writer-refused`, whose relay takes nothing). No network; synthetic posts only.
final class PostActionsUITests: XCTestCase {
  private static let note = "Synthetic note 39"
  private static let own = "A synthetic post of the account's own."

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(_ account: String) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", account]
    app.launch()
    XCTAssertTrue(row(app, Self.note).waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  func testTheHeartFillsAndIsTakenBack() {
    let app = launch("account-writer")
    let heart = row(app, Self.note).buttons["row.action.react"]
    XCTAssertFalse(heart.isSelected)
    heart.tap()
    XCTAssertTrue(heart.wait(for: \.isSelected, toEqual: true, timeout: 5))
    XCTAssertFalse(row(app, Self.own).buttons["row.action.react"].isSelected, "another post's heart filled")
    heart.tap()
    XCTAssertTrue(heart.wait(for: \.isSelected, toEqual: false, timeout: 5))
  }

  /// The repost comes into Home as a row of the account's own, drawing the same post: its button is on that post too.
  @MainActor
  func testARepostAsksOnceAndIsTakenBack() {
    let app = launch("account-writer")
    let strips = app.buttons.matching(identifier: "row.repost.strip")
    let before = strips.count
    let repost = row(app, Self.note).buttons["row.action.repost"]
    repost.tap()
    let confirm = app.buttons.matching(NSPredicate(format: "label == 'Repost' AND identifier != 'row.action.repost'"))
    XCTAssertTrue(confirm.firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(repost.isSelected, "it reposted without asking")
    confirm.firstMatch.tap()
    XCTAssertTrue(repost.wait(for: \.isSelected, toEqual: true, timeout: 5))
    XCTAssertTrue(strips.element(boundBy: before).waitForExistence(timeout: 5), "the repost is not in Home")

    repost.tap()
    let undo = app.buttons["Undo repost"]
    XCTAssertTrue(undo.waitForExistence(timeout: 5))
    undo.tap()
    XCTAssertTrue(repost.wait(for: \.isSelected, toEqual: false, timeout: 5))
    XCTAssertTrue(strips.element(boundBy: before).waitForNonExistence(timeout: 5), "the repost is still in Home")
  }

  @MainActor
  func testAnOwnPostIsDeletedAfterAQuestion() {
    let app = launch("account-writer")
    app.staticTexts[Self.own].firstMatch.tap()
    let post = app.descendants(matching: .any)["post.opened"]
    XCTAssertTrue(post.waitForExistence(timeout: 10))
    let more = post.buttons["row.action.more"]
    more.tap()
    app.buttons["Delete post"].tap()
    let question = app.alerts["Delete this post?"]
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    question.buttons["Cancel"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    XCTAssertTrue(post.waitForExistence(timeout: 5))

    more.tap()
    app.buttons["Delete post"].tap()
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    // A tap while the alert still comes in is lost.
    sleep(1)
    question.buttons["Delete"].tap()
    XCTAssertTrue(app.staticTexts["This post was deleted"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(row(app, Self.note).waitForExistence(timeout: 5))
    XCTAssertTrue(row(app, Self.own).waitForNonExistence(timeout: 5), "the deleted post is still in Home")
  }

  /// Without the buttons under the posts "Not sent" stands over the line that opens the author, and has to take the tap.
  @MainActor
  func testAPostNoRelayTookIsTriedAgainOrDiscarded() {
    let app = launch("account-writer-refused")
    let own = row(app, Self.own)
    app.openSettings("display")
    app.pick("Hidden", of: "settings.postButtons")
    app.closeSettings()
    own.buttons["row.notSent"].tap()
    let giveUp = app.buttons["row.notSent.discard"].firstMatch
    XCTAssertTrue(giveUp.waitForExistence(timeout: 5), "the sign leads nowhere")
    giveUp.tap()
    XCTAssertTrue(app.alerts["Discard this post?"].waitForExistence(timeout: 5))
    app.alerts.buttons["Cancel"].tap()
    app.openSettings("display")
    app.pick("Shown", of: "settings.postButtons")
    app.closeSettings()

    let height = own.frame.height
    own.buttons["row.notSent.discard"].tap()
    let question = app.alerts["Discard this post?"]
    XCTAssertTrue(question.waitForExistence(timeout: 5), "its text would be lost without a question")
    question.buttons["Cancel"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 5))

    own.buttons["row.notSent.retry"].tap()
    XCTAssertTrue(own.buttons["row.action.react"].waitForExistence(timeout: 5))
    let more = own.buttons["row.action.more"]
    XCTAssertEqual(more.value as? String, "0 of 1 relay", "nothing says that it still waits")
    XCTAssertEqual(own.frame.height, height, "the row changed its height")
  }

  /// A quote is written in the composer, over the post it shows, and is a post of its own.
  @MainActor
  func testAQuoteShowsThePostItIsAbout() {
    let app = launch("account-writer")
    row(app, Self.note).buttons["row.action.repost"].tap()
    let quote = app.buttons["Quote"]
    XCTAssertTrue(quote.waitForExistence(timeout: 5))
    quote.tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    let quoted = app.descendants(matching: .any)["composer.quoted"]
    // The composer is there first, and reads the post meanwhile.
    let isRead = expectation(for: NSPredicate(format: "label CONTAINS %@", Self.note), evaluatedWith: quoted)
    XCTAssertEqual(XCTWaiter.wait(for: [isRead], timeout: 5), .completed, quoted.label)
    XCTAssertGreaterThanOrEqual(quoted.frame.minY, text.frame.maxY)
    text.typeText("Worth reading")
    app.postAndClose()
    XCTAssertTrue(row(app, "Worth reading").waitForExistence(timeout: 5))
  }

  /// Right to reply, left to repost, further left to the conversation; a short one does nothing, and the list scrolls as
  /// before. Then each does what was chosen for it in the settings.
  @MainActor
  func testSwipesOnAPost() {
    let app = launch("account-writer")
    let post = row(app, Self.note)
    let start = post.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
    func swipe(_ x: CGFloat) {
      start.press(
        forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: x, dy: 0)), withVelocity: .slow,
        thenHoldForDuration: 0.1)
    }
    swipe(-40)
    XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1), "a short swipe did something")

    swipe(-110)
    let question = app.alerts["Repost this post?"]
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    question.buttons["Cancel"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 5))

    swipe(110)
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    app.buttons["composer.height"].tap()
    let answered = app.descendants(matching: .any)["composer.answered"]
    XCTAssertTrue(answered.waitForExistence(timeout: 5))
    XCTAssertTrue(answered.label.contains(Self.note))
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))

    let top = post.frame.minY
    start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 20, dy: -200)))
    XCTAssertLessThan(post.frame.minY, top - 100, "the list did not scroll")
    app.swipeDown()

    app.openSettings("gestures")
    app.pick("React", of: "settings.swipe.shortRight")
    app.pick("Nothing", of: "settings.swipe.shortLeft")
    app.closeSettings()
    swipe(-110)
    XCTAssertFalse(question.waitForExistence(timeout: 1), "a swipe with nothing on it did something")
    swipe(110)
    XCTAssertTrue(post.buttons["row.action.react"].wait(for: \.isSelected, toEqual: true, timeout: 5))

    swipe(-185)
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 5))
  }

  @MainActor
  func testAPersonIsFollowedAndUnfollowedOnTheirProfile() {
    let app = launch("account-writer")
    row(app, Self.note).buttons["row.name"].tap()
    let follow = app.buttons["profile.follow"]
    XCTAssertTrue(follow.waitForExistence(timeout: 10))
    XCTAssertEqual(follow.label, "Follow")
    follow.tap()
    XCTAssertTrue(follow.wait(for: \.label, toEqual: "Following", timeout: 5))
    follow.tap()
    let unfollow = app.buttons["Unfollow"]
    XCTAssertTrue(unfollow.waitForExistence(timeout: 5))
    unfollow.tap()
    XCTAssertTrue(follow.wait(for: \.label, toEqual: "Follow", timeout: 5))
  }
}
