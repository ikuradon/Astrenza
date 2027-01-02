import XCTest

extension XCUIApplication {
  /// "Post" in the composer, which then closes. After typing, the first tap may only bring the keyboard on the screen
  /// back, and the sheet rises away from under it (docs/pitfalls.md).
  @MainActor
  func postAndClose(file: StaticString = #filePath, line: UInt = #line) {
    let (post, text) = (buttons["composer.post"], descendants(matching: .any)["composer.text"])
    post.tap()
    // While it is sent, the button is off.
    if !text.waitForNonExistence(timeout: 3), post.exists, post.isEnabled { post.tap() }
    XCTAssertTrue(text.waitForNonExistence(timeout: 10), "the composer stays open", file: file, line: line)
  }
}
