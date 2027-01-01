import UIKit
import XCTest

/// Pasting in the composer (docs/spec.md, "Pictures in a post"), on the fixture account that writes. What is copied comes
/// from the test, which is another app to iOS: were anything read without a tap on one of the system's buttons, iOS would
/// ask, and the pictures would not come. No network.
final class ComposerPasteUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { UIPasteboard.general.items = [] }
  }

  /// Four copied pictures come with one tap, in the low sheet, and the button goes. The menu still takes words then, and
  /// what a post cannot have, and says so.
  @MainActor
  func testCopiedPicturesComeWithOneTap() {
    let pictures = [UIColor.systemTeal, .systemOrange, .systemPink, .systemGreen].map(square)
    UIPasteboard.general.items = pictures.map { ["public.png": $0] }
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", "account-writer"]
    app.launch()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    app.buttons["home.compose"].tap()
    let text = app.descendants(matching: .any)["composer.text"]
    XCTAssertTrue(text.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    let paste = app.buttons["composer.paste"]
    XCTAssertTrue(paste.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["composer.height"].exists && text.frame.minY > app.frame.height / 3, "not low")
    paste.stands(in: text)
    attach(app, "paste-offered")
    paste.tap()
    let shown = app.descendants(matching: .any).matching(identifier: "composer.picture")
    XCTAssertTrue(shown.element(boundBy: 3).waitForExistence(timeout: 10))
    XCTAssertEqual(shown.count, 4)
    XCTAssertTrue(paste.waitForNonExistence(timeout: 5))
    attach(app, "paste-pasted")

    UIPasteboard.general.string = "Some words"
    pasteFromMenu(app)
    wait(for: [expectation(for: NSPredicate(format: "value == %@", "Some words"), evaluatedWith: text)], timeout: 5)

    UIPasteboard.general.setData(Data("%PDF-1.4".utf8), forPasteboardType: "com.adobe.pdf")
    pasteFromMenu(app)
    XCTAssertTrue(app.descendants(matching: .any)["composer.problem"].waitForExistence(timeout: 5))
    XCTAssertEqual(shown.count, 4)
    attach(app, "paste-refused")
  }

  @MainActor
  private func pasteFromMenu(_ app: XCUIApplication) {
    app.buttons["composer.menu"].tap()
    let paste = app.buttons["Paste"]
    XCTAssertTrue(paste.waitForExistence(timeout: 5))
    XCTAssertTrue(paste.isEnabled)
    attach(app, "paste-menu")
    paste.tap()
  }

  @MainActor
  private func square(_ color: UIColor) -> Data {
    UIGraphicsImageRenderer(size: CGSize(width: 200, height: 200)).pngData {
      color.setFill()
      $0.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
    }
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

extension XCUIElement {
  /// Of the paste button: it takes no room of its own from the text. The sheet may still be on its way up, and the two are
  /// asked for one after the other.
  @MainActor
  func stands(in text: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    var seen = ""
    for _ in 0..<5 {
      let (button, editor, isHittable) = (frame, text.frame, isHittable)
      // The two may share an edge.
      if isHittable, editor.insetBy(dx: -0.5, dy: -0.5).contains(button) { return }
      seen = "it is at \(button), the text at \(editor), hittable: \(isHittable)"
      Thread.sleep(forTimeInterval: 0.5)
    }
    XCTFail(seen, file: file, line: line)
  }
}
