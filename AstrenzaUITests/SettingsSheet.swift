import XCTest

/// The settings are a sheet over the tabs (docs/spec.md, "Tabs").
extension XCUIApplication {
  /// Opens them from the picture at the top left of Home, which is on screen.
  @MainActor
  func openSettings(file: StaticString = #filePath, line: UInt = #line) {
    let picture = buttons["home.accounts"]
    XCTAssertTrue(picture.waitForExistence(timeout: 10), file: file, line: line)
    picture.tap()
    let entry = buttons["home.settings"]
    XCTAssertTrue(entry.waitForExistence(timeout: 5), file: file, line: line)
    entry.tap()
    XCTAssertTrue(navigationBars["Settings"].waitForExistence(timeout: 10), file: file, line: line)
  }

  /// Closes them from their first screen.
  @MainActor
  func closeSettings(file: StaticString = #filePath, line: UInt = #line) {
    buttons["settings.done"].tap()
    XCTAssertTrue(navigationBars["Settings"].waitForNonExistence(timeout: 5), file: file, line: line)
  }
}
