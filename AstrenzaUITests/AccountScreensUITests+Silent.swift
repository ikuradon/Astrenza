import XCTest

/// The first look-up of an account that no relay answers, and one without a network (docs/spec.md, "Signing in").
extension AccountScreensUITests {
  @MainActor
  func testASilentLookUpIsNoAccountAndIsTriedAgain() {
    let large = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    for (name, app, arguments) in [
      ("light", XCUIApplication.inEnglish(), []), ("ja-dark", .inJapanese(), []), ("large", .inEnglish(), large),
    ] {
      XCUIDevice.shared.appearance = name == "ja-dark" ? .dark : .light
      app.launchArguments += ["-AstrenzaAccountFixture", "entry-silent"] + arguments
      app.launch()
      let field = app.textFields["entry.field"]
      XCTAssertTrue(field.waitForExistence(timeout: 10))
      field.tap()
      field.typeText("reader@example.com\n")
      let again = app.buttons["entry.tryAgain"]
      // With a large text it is below the fold, where a form has no rows yet.
      if !again.waitForExistence(timeout: 5) { scroll(app, to: again) }
      XCTAssertTrue(
        app.buttons["entry.confirm"].waitForNonExistence(timeout: 5),
        "an account nobody knows anything of can be opened")
      attach(app, "entry-unanswered-\(name)")
      again.tap()
      let waits = app.descendants(matching: .any)["entry.status"].firstMatch
      XCTAssertTrue(waits.waitForExistence(timeout: 3), name)
      attach(app, "entry-offline-\(name)")
      let found = app.buttons["entry.confirm"]
      XCTAssertTrue(found.waitForExistence(timeout: 10), "it did not go on by itself")
    }
  }
}
