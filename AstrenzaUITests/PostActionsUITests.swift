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
    let app = XCUIApplication()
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
    XCTAssertFalse(row(app, Self.note).buttons["row.action.more"].exists, "somebody else's post offers to be deleted")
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
    XCTAssertTrue(post.exists)

    more.tap()
    app.buttons["Delete post"].tap()
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    // A tap while the alert still comes in is lost.
    sleep(1)
    question.buttons["Delete"].tap()
    XCTAssertTrue(app.staticTexts["This post was deleted"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(row(app, Self.note).waitForExistence(timeout: 5))
    XCTAssertFalse(row(app, Self.own).exists, "the deleted post is still in Home")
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
    XCTAssertTrue(own.images["row.waiting"].waitForExistence(timeout: 5), "nothing says that it still waits")
    XCTAssertEqual(own.frame.height, height, "the row changed its height")
  }

  /// A reaction is on no list: the settings say that no relay took it, and why.
  @MainActor
  func testWhatIsNoPostAndWasNotSentIsInTheSettings() {
    let app = launch("account-writer-refused")
    let heart = row(app, Self.note).buttons["row.action.react"]
    heart.tap()
    XCTAssertTrue(heart.wait(for: \.isSelected, toEqual: true, timeout: 5))
    app.tabBars.buttons["Settings"].tap()
    let title = app.staticTexts["Reaction"]
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'only members may write'")).firstMatch.exists)
    // The newest first: the reaction's.
    app.buttons["Discard"].firstMatch.tap()
    XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    app.tabBars.buttons["Home"].tap()
    XCTAssertTrue(heart.wait(for: \.isSelected, toEqual: false, timeout: 5))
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
        alert.staticTexts["This account is read-only. Add its private key in Settings to write."].exists, button)
      alert.buttons["OK"].tap()
      XCTAssertTrue(alert.waitForNonExistence(timeout: 5), button)
    }
    XCTAssertFalse(post.buttons["row.action.react"].isSelected)
    post.buttons["row.action.share"].tap()
    let address = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'nostr:nevent1'"))
    XCTAssertTrue(address.firstMatch.waitForExistence(timeout: 10), "no share sheet with the post's address")
  }
}
