import XCTest

/// The buttons under a post (docs/spec.md, "Writing") on the synthetic accounts that write (`account-writer`, and
/// `account-writer-refused`, whose relay takes nothing) and on the read-only one. No network; synthetic posts only.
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

  @MainActor
  func testAPostNoRelayTookIsTriedAgainOrDiscarded() {
    let app = launch("account-writer-refused")
    let own = row(app, Self.own)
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

  /// A reaction is on no list: the settings say that no relay took it, and why.
  @MainActor
  func testWhatIsNoPostAndWasNotSentIsInTheSettings() {
    let app = launch("account-writer-refused")
    let heart = row(app, Self.note).buttons["row.action.react"]
    heart.tap()
    XCTAssertTrue(heart.wait(for: \.isSelected, toEqual: true, timeout: 5))
    // The account's picture counts them, and says so.
    let count = NSPredicate(format: "value CONTAINS '2 not sent'")
    let picture = expectation(for: count, evaluatedWith: app.buttons["home.accounts"])
    XCTAssertEqual(XCTWaiter.wait(for: [picture], timeout: 5), .completed)
    attach(app, "not-sent-badge")
    XCUIDevice.shared.appearance = .dark
    Thread.sleep(forTimeInterval: 1)
    attach(app, "not-sent-badge-dark")
    XCUIDevice.shared.appearance = .light
    app.buttons["home.accounts"].tap()
    XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 5))
    attach(app, "not-sent-menu")
    app.buttons["home.settings"].tap()
    XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
    app.openSettings("unsent")
    let title = app.staticTexts["Reaction"]
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'only members may write'")).firstMatch.exists)
    // The newest first: the reaction's.
    app.buttons["Discard"].firstMatch.tap()
    XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    // A question about one shows over the settings.
    app.buttons["Discard"].firstMatch.tap()
    let question = app.alerts["Discard this post?"]
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    attach(app, "not-sent-question")
    question.buttons["Cancel"].tap()
    app.closeSettings()
    XCTAssertTrue(heart.wait(for: \.isSelected, toEqual: false, timeout: 5))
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
    app.buttons["composer.post"].tap()
    XCTAssertTrue(text.waitForNonExistence(timeout: 5))
    XCTAssertTrue(row(app, "Worth reading").waitForExistence(timeout: 5))
  }

  /// Right to reply, left to repost, further left to the conversation; a short one does nothing, and the list scrolls as
  /// before.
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

    swipe(-185)
    XCTAssertTrue(app.descendants(matching: .any)["post.opened"].waitForExistence(timeout: 5))
  }

  @MainActor
  func testALongPressOpensThePostsMenu() {
    let app = launch("account-writer")
    let own = row(app, Self.own)
    own.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(forDuration: 1)
    XCTAssertTrue(app.buttons["Delete post"].waitForExistence(timeout: 5))
    // The menu's, not a heart behind it, which iOS 27 finds first.
    let react = NSPredicate(format: "label == 'React' AND identifier != 'row.action.react'")
    app.buttons.matching(react).firstMatch.tap()
    XCTAssertTrue(own.buttons["row.action.react"].wait(for: \.isSelected, toEqual: true, timeout: 5))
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

  @MainActor
  func testAReadOnlyAccountSaysWhyAndCanShare() {
    let app = launch("account")
    let post = row(app, Self.note)
    let alert = app.alerts.firstMatch
    for button in ["row.action.reply", "row.action.repost", "row.action.react"] {
      post.buttons[button].tap()
      XCTAssertTrue(alert.waitForExistence(timeout: 5), button)
      XCTAssertTrue(
        alert.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'This account is read-only.'")).firstMatch
          .exists, button)
      alert.buttons["OK"].tap()
      XCTAssertTrue(alert.waitForNonExistence(timeout: 5), button)
    }
    XCTAssertFalse(post.buttons["row.action.react"].isSelected)
    post.buttons["row.action.share"].tap()
    let address = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'nostr:nevent1'"))
    XCTAssertTrue(address.firstMatch.waitForExistence(timeout: 10), "no share sheet with the post's address")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
