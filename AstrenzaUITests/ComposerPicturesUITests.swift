import UIKit
import XCTest

/// Pictures in a post on the fixture account that writes (docs/spec.md, "Pictures in a post"): the button adds synthetic
/// pictures instead of opening the system's picker, and the server is in memory. No network.
final class ComposerPicturesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  private func launch(_ arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments +=
      ["-AstrenzaAccountFixture", "account-writer", "-AstrenzaFixturePicker", "synthetic"] + arguments
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  /// Opens the composer and adds as many pictures as asked.
  @MainActor
  private func compose(_ app: XCUIApplication, pictures: Int) {
    app.buttons["home.compose"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.text"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    for count in 0..<pictures {
      app.buttons["composer.addPictures"].tap()
      let shown = app.descendants(matching: .any).matching(identifier: "composer.picture")
      XCTAssertTrue(shown.element(boundBy: count).waitForExistence(timeout: 10))
    }
  }

  @MainActor
  func testAPostWithPicturesAsksForAServerOnceAndShowsThem() {
    let app = launch()
    compose(app, pictures: 2)
    app.descendants(matching: .any)["composer.text"].typeText("Hills, twice")
    app.buttons["composer.picture.describe"].firstMatch.tap()
    let description = app.descendants(matching: .any)["picture.description"]
    XCTAssertTrue(description.waitForExistence(timeout: 5))
    description.typeText("Green hills under a blue sky")
    attach(app, "pictures-description")
    app.buttons["picture.done"].tap()
    XCTAssertTrue(description.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["composer.chooseServer"].waitForExistence(timeout: 5))
    attach(app, "pictures-composer")

    app.buttons["composer.post"].tap()
    let address = app.textFields["pictureServer.address"]
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    address.typeText("localhost\n")
    XCTAssertTrue(app.descendants(matching: .any)["pictureServer.problem"].waitForExistence(timeout: 5))
    attach(app, "pictures-server")
    address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 9) + "pictures.example.com")
    app.buttons["pictureServer.save"].tap()
    let line = app.staticTexts["composer.pictureServer"]
    XCTAssertTrue(line.waitForExistence(timeout: 5))
    XCTAssertEqual(line.label, "Post sends the pictures to pictures.example.com")

    app.buttons["composer.post"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.text"].waitForNonExistence(timeout: 10))
    let post = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "Hills, twice")).firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Green hills under a blue sky"].waitForExistence(timeout: 5))
    attach(app, "pictures-posted")

    app.openSettings("pictureServer")
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    XCTAssertEqual(address.value as? String, "pictures.example.com")
    attach(app, "pictures-settings")

    // One that is typed and not saved is kept, and the row that leads there says so.
    address.tap()
    address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + "other.example.com")
    app.navigationBars.buttons.firstMatch.tap()
    let row = app.buttons["settings.pictureServer"]
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertTrue(row.label.contains("Not saved"), row.label)
    attach(app, "pictures-settings-not-saved")
    row.tap()
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    XCTAssertEqual(address.value as? String, "other.example.com")
    attach(app, "pictures-settings-kept")
    app.buttons["pictureServer.revert"].tap()
    XCTAssertEqual(address.value as? String, "pictures.example.com")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertFalse(row.label.contains("Not saved"), row.label)
  }

  /// With the largest text and a quoted post there is still room to write, and nothing is under the title or the
  /// keyboard. So there is in a reply.
  @MainActor
  func testAQuoteWithPicturesFitsWithTheLargestText() {
    for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityXXXL"] {
      let app = launch(["-UIPreferredContentSizeCategoryName", size, "-AutomaticMinimizationEnabled", "NO"])
      let post = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "Synthetic note 39:")).firstMatch
      XCTAssertTrue(post.waitForExistence(timeout: 5))
      post.buttons["row.action.repost"].tap()
      app.buttons["Quote"].firstMatch.tap()
      let text = app.descendants(matching: .any)["composer.text"]
      XCTAssertTrue(text.waitForExistence(timeout: 5))
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
      text.typeText("Hills")
      // Typing takes the keyboard off the screen, and this tap brings it back.
      app.buttons["composer.addPictures"].tap()
      XCTAssertTrue(app.descendants(matching: .any)["composer.picture"].waitForExistence(timeout: 10))
      XCTAssertTrue(app.buttons["composer.chooseServer"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "pictures-quote-\(size.suffix(4))")
      // What does not fit goes over both ends, and the keyboard's frame leaves out its row of suggestions.
      XCTAssertGreaterThanOrEqual(text.frame.minY, app.navigationBars["Quote"].frame.maxY, "too high at \(size)")
      for button in ["composer.addPictures", "composer.picture.remove", "composer.picture.describe"] {
        XCTAssertTrue(app.buttons[button].isHittable, "\(button) at \(size)")
      }
      XCTAssertGreaterThan(text.frame.height, 40, "no room to write at \(size)")

      app.buttons["composer.menu"].tap()
      let protect = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Protect this post'")).firstMatch
      XCTAssertTrue(protect.waitForExistence(timeout: 5))
      for _ in 0..<3 where !protect.isHittable { app.swipeUp() }
      protect.tap()
      let note = app.descendants(matching: .any)["composer.protected"]
      XCTAssertTrue(note.waitForExistence(timeout: 5))
      // Who may miss it is said where there is room for that.
      if size.hasSuffix("CategoryL") { XCTAssertTrue(note.label.contains("name or quote"), note.label) }
      sleep(1)
      attach(app, "pictures-quote-protected-\(size.suffix(4))")
      XCTAssertGreaterThanOrEqual(text.frame.minY, app.navigationBars["Quote"].frame.maxY, "too high at \(size)")
      XCTAssertGreaterThan(text.frame.height, 40, "no room to write at \(size)")
      if size.hasSuffix("CategoryL") {
        app.buttons["composer.cancel"].tap()
        XCTAssertTrue(text.waitForNonExistence(timeout: 5))
        aReplyLeavesTheRoomToWrite(app, to: post)
      }
      app.terminate()
    }
  }

  /// Whatever stands around the text, the line being written stays in sight, and the answered post does not come by itself
  /// to take its room.
  @MainActor
  private func aReplyLeavesTheRoomToWrite(_ app: XCUIApplication, to post: XCUIElement) {
    addTeardownBlock { @MainActor in UIPasteboard.general.items = [] }
    UIPasteboard.general.setData(Data("%PDF-1.4".utf8), forPasteboardType: "com.adobe.pdf")
    post.buttons["row.action.reply"].tap()
    let (text, menu) = (app.descendants(matching: .any)["composer.text"], app.buttons["composer.menu"])
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    text.typeText("One\nTwo")
    // The keyboard leaves at the first letter in some runs, and there would be room for everything. The next touch brings
    // it back.
    for _ in 0..<3 where menu.frame.maxY > app.frame.height * 2 / 3 {
      text.tap()
      sleep(1)
    }
    XCTAssertLessThan(menu.frame.maxY, app.frame.height * 2 / 3, "without the keyboard")
    app.buttons["composer.addPictures"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.picture"].waitForExistence(timeout: 10))
    app.buttons["composer.warning"].tap()
    XCTAssertTrue(app.textFields["composer.warning.reason"].waitForExistence(timeout: 5))
    menu.tap()
    XCTAssertTrue(app.buttons["Paste"].waitForExistence(timeout: 5))
    app.buttons["Paste"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["composer.problem"].waitForExistence(timeout: 5))
    sleep(1)
    attach(app, "pictures-reply-parts")
    XCTAssertTrue(app.descendants(matching: .any)["composer.answered"].waitForNonExistence(timeout: 5))
    XCTAssertGreaterThan(text.frame.height, 40, "no line to write in")
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
