import UIKit
import XCTest

/// How high the composer's sheet stands (docs/spec.md, "The composer"), on the fixture account that writes. No network.
final class ComposerHeightUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  private func launch(_ app: XCUIApplication, size: String = "L") -> XCUIApplication {
    app.launchArguments += [
      "-AstrenzaAccountFixture", "account-writer", "-AstrenzaFixturePicker", "synthetic",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)",
    ]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func compose(_ app: XCUIApplication, with button: XCUIElement? = nil) -> XCUIElement {
    (button ?? app.buttons["home.compose"]).tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    return text
  }

  /// It stands low on the keyboard, grows with the text, goes where it is pulled, and closes from there with its draft.
  /// Nothing behind it moves.
  @MainActor
  func testItOpensLowGrowsAndIsPulled() {
    let app = launch(.inEnglish())
    let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "Synthetic note 39:")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    let (place, screen) = (row.frame, app.frame.height)
    let (text, post, bar) = (compose(app), app.buttons["composer.post"], app.navigationBars["New post"])
    XCTAssertGreaterThan(post.frame.minY, screen / 3, "out of the thumb's reach")
    XCTAssertEqual(row.frame, place)
    attach(app, "height-low")

    text.typeText("One line")
    let low = text.frame.height
    text.typeText((2...6).map { "\nLine \($0)" }.joined())
    XCTAssertGreaterThan(text.frame.height, low + 40, "it did not grow")
    XCTAssertGreaterThan(bar.frame.minY, 100, "more than the text needs")
    attach(app, "height-grown")

    let handle = app.buttons["composer.height"]
    pull(bar, by: -250)
    XCTAssertLessThan(bar.frame.minY, 100, "not full")
    attach(app, "height-full")
    pull(handle, by: 250)
    XCTAssertGreaterThan(post.frame.minY, screen / 3, "not low")
    XCTAssertLessThan(text.frame.height, low + 20)
    XCTAssertEqual(row.frame, place)
    pull(handle, by: -250)
    XCTAssertLessThan(bar.frame.minY, 100, "not full")
    pull(bar, by: 250)
    XCTAssertGreaterThan(post.frame.minY, screen / 3, "not low")
    pull(handle, by: 200)
    XCTAssertTrue(text.waitForNonExistence(timeout: 5), "it did not close")
    XCTAssertEqual((compose(app).value as? String)?.hasSuffix("Line 6"), true)
  }

  /// In Japanese in the dark, and with the largest text: a reply says whom it answers, and shows the post once there is
  /// room.
  @MainActor
  func testAReplyFitsEverywhere() {
    XCUIDevice.shared.appearance = .dark
    for (name, app, size) in [
      ("japanese", XCUIApplication.inJapanese(), "L"), ("largest", XCUIApplication.inEnglish(), "AccessibilityXXXL"),
    ] {
      let app = launch(app, size: size)
      let text = compose(app, with: app.buttons.matching(identifier: "row.action.reply").firstMatch)
      XCTAssertTrue(app.buttons["composer.people"].waitForExistence(timeout: 5))
      XCTAssertGreaterThan(text.frame.height, 60, "no room to write at \(size)")
      attach(app, "height-reply-\(name)")
      app.buttons["composer.height"].tap()
      XCTAssertTrue(app.descendants(matching: .any)["composer.answered"].waitForExistence(timeout: 5))
      XCTAssertGreaterThan(text.frame.height, 60, "no room to write at \(size)")
      attach(app, "height-reply-full-\(name)")
      app.terminate()
    }
  }

  /// Whatever stands around the text, the line being written stays in sight, and the answered post does not come by itself
  /// to take its room.
  @MainActor
  func testAReplyLeavesTheRoomToWrite() {
    addTeardownBlock { @MainActor in UIPasteboard.general.items = [] }
    UIPasteboard.general.setData(Data("%PDF-1.4".utf8), forPasteboardType: "com.adobe.pdf")
    for size in ["L", "XXXL"] {
      let app = XCUIApplication.inEnglish()
      // The one on the screen would leave at the first letter, and there would be room for everything.
      app.launchArguments += ["-AutomaticMinimizationEnabled", "NO"]
      let text = compose(
        launch(app, size: size), with: app.buttons.matching(identifier: "row.action.reply").firstMatch)
      text.typeText("One\nTwo")
      // It leaves in some runs all the same. The next touch brings it back.
      let menu = app.buttons["composer.menu"]
      for _ in 0..<3 where menu.frame.maxY > app.frame.height * 2 / 3 {
        text.tap()
        Thread.sleep(forTimeInterval: 1)
      }
      XCTAssertLessThan(menu.frame.maxY, app.frame.height * 2 / 3, "without the keyboard")
      app.buttons["composer.addPictures"].tap()
      XCTAssertTrue(app.descendants(matching: .any)["composer.picture"].waitForExistence(timeout: 10))
      app.buttons["composer.warning"].tap()
      XCTAssertTrue(app.textFields["composer.warning.reason"].waitForExistence(timeout: 5))
      app.buttons["composer.menu"].tap()
      XCTAssertTrue(app.buttons["Paste"].waitForExistence(timeout: 5))
      app.buttons["Paste"].tap()
      XCTAssertTrue(app.descendants(matching: .any)["composer.problem"].waitForExistence(timeout: 5))
      Thread.sleep(forTimeInterval: 1)
      attach(app, "height-reply-parts-\(size)")
      XCTAssertTrue(app.descendants(matching: .any)["composer.answered"].waitForNonExistence(timeout: 5))
      XCTAssertGreaterThan(text.frame.height, 40, "no line to write in at \(size)")
      app.terminate()
    }
  }

  /// A finger that rests on the text takes the cursor along, wherever it goes. One that is drawn over it at once pulls the
  /// sheet.
  @MainActor
  func testAFingerHeldOnTheTextDoesNotClose() {
    for (size, x, y) in [("AccessibilityL", 45.0, 30.0), ("L", 200, 18)] {
      let app = launch(.inEnglish(), size: size)
      let text = compose(app)
      text.typeText("Some words\nSome more\nThe last")
      let place = text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
      place.tap()
      // Not a double tap.
      Thread.sleep(forTimeInterval: 1)
      place.press(
        forDuration: 1, thenDragTo: place.withOffset(CGVector(dx: 0, dy: 110)), withVelocity: .slow,
        thenHoldForDuration: 0.4)
      XCTAssertFalse(text.waitForNonExistence(timeout: 2), "it closed at \(size)")
      attach(app, "height-held-\(size)")
      pull(text, by: 200)
      XCTAssertTrue(text.waitForNonExistence(timeout: 5), "it did not close at \(size)")
      app.terminate()
    }
  }

  @MainActor
  private func pull(_ element: XCUIElement, by distance: CGFloat) {
    let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)))
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
