import XCTest

/// Timelines with conditions, on the same account.
extension TimelinesUITests {
  /// Two conditions at once, then others for the same timeline.
  @MainActor
  func testATimelineWithTwoConditionsIsAddedAndChanged() {
    let app = launch("fresh")
    let title = app.buttons["home.timeline"]
    XCTAssertTrue(post(in: app, "Synthetic note 39").waitForExistence(timeout: 10))
    openForm(app, title)
    attach(app, "conditions-form-new")
    type("synthetic", into: "timelines.words", in: app)
    type("word1", into: "timelines.without", in: app)
    attach(app, "conditions-form")
    app.buttons["timelines.save"].tap()
    XCTAssertTrue(app.textFields["timelines.name"].waitForExistence(timeout: 5))
    attach(app, "conditions-editor")
    app.buttons["timelines.done"].tap()
    title.tap()
    tap("synthetic · without word1", in: app)
    XCTAssertTrue(post(in: app, "Synthetic picture").waitForExistence(timeout: 5))
    XCTAssertTrue(post(in: app, "A synthetic quote").waitForExistence(timeout: 5))
    XCTAssertTrue(post(in: app, "Synthetic note").waitForNonExistence(timeout: 5))
    attach(app, "conditions-timeline")

    title.tap()
    tap("timelines.edit", in: app)
    tap("timelines.change", in: app)
    choose("Links", from: "timelines.shows", in: app)
    tap("timelines.language", in: app)
    tap("timelines.language.en", in: app)
    attach(app, "conditions-languages")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    tap("timelines.save", in: app)
    tap("timelines.done", in: app)
    XCTAssertTrue(post(in: app, "for the walk!").waitForExistence(timeout: 5))
    XCTAssertTrue(post(in: app, "Synthetic picture").waitForNonExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "Links · synthetic · without word1 · English")
    XCTAssertGreaterThan(title.frame.minX, app.buttons["home.accounts"].frame.maxX, "a long title is cut")
    XCTAssertLessThan(title.frame.maxX, app.buttons["home.diagnostics"].frame.minX, "a long title is cut")
    let end = app.descendants(matching: .any)["timeline.end"]
    XCTAssertTrue(end.waitForExistence(timeout: 20))
    attach(app, "conditions-changed")
    app.terminate()
    showNothingLargeAndDark()
  }

  /// Words that are too many cannot be saved, and a private key stays in no field.
  @MainActor
  func testWhatATimelineCannotKeepIsRefused() {
    let app = launch("fresh", size: "UICTContentSizeCategoryAccessibilityXL")
    let title = app.buttons["home.timeline"]
    XCTAssertTrue(title.waitForExistence(timeout: 10))
    openForm(app, title)
    let save = app.buttons["timelines.save"]
    let without = app.textFields["timelines.without"]
    for _ in 0..<6 where !without.isHittable { app.swipeUp(velocity: .slow) }
    without.tap()
    without.typeText(String(repeating: "word ", count: 51) + "end")
    let problem = app.staticTexts["timelines.without.problem"]
    XCTAssertTrue(problem.waitForExistence(timeout: 5))
    attach(app, "conditions-too-long")
    XCTAssertTrue(problem.isHittable, "the keyboard hides it")
    XCTAssertFalse(save.isEnabled)
    without.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
    XCTAssertTrue(problem.waitForNonExistence(timeout: 5))
    XCTAssertTrue(save.isEnabled)
    save.tap()

    let name = app.textFields["timelines.name"]
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    name.tap()
    name.typeText("Cats\n")
    name.tap()
    name.typeText(" nsec1")
    XCTAssertTrue(app.staticTexts["timelines.keyRefused"].waitForExistence(timeout: 5))
    XCTAssertEqual(name.value as? String, "Cats")
    attach(app, "conditions-name-refused")
    app.buttons["timelines.done"].tap()
  }

  /// It opens on that timeline again. With conditions that no post meets it says so.
  @MainActor
  private func showNothingLargeAndDark() {
    let app = launch("kept", size: "UICTContentSizeCategoryAccessibilityXL", appearance: .dark)
    let title = app.buttons["home.timeline"]
    XCTAssertTrue(post(in: app, "for the walk!").waitForExistence(timeout: 10))
    attach(app, "conditions-timeline-large-dark")
    title.tap()
    tap("timelines.edit", in: app)
    XCTAssertTrue(app.buttons["timelines.change"].waitForExistence(timeout: 5))
    attach(app, "conditions-editor-large-dark")
    tap("timelines.change", in: app)
    XCTAssertTrue(app.buttons["timelines.save"].waitForExistence(timeout: 5))
    attach(app, "conditions-form-large-dark")
    type(" nowhere", into: "timelines.words", in: app)
    let language = app.buttons["timelines.language"]
    for _ in 0..<6 where !language.isHittable { app.swipeUp(velocity: .slow) }
    attach(app, "conditions-form-end-large-dark")
    language.tap()
    XCTAssertTrue(app.buttons["timelines.language.en"].waitForExistence(timeout: 5))
    attach(app, "conditions-languages-large-dark")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    tap("timelines.save", in: app)
    tap("timelines.done", in: app)
    let nothing = app.descendants(matching: .any)["home.nothingFits"].firstMatch
    XCTAssertTrue(nothing.waitForExistence(timeout: 20))
    attach(app, "conditions-nothing-large-dark")
  }

  @MainActor
  private func type(_ text: String, into field: String, in app: XCUIApplication) {
    let field = app.textFields[field]
    for _ in 0..<6 where !field.isHittable { app.swipeUp(velocity: .slow) }
    field.tap()
    field.typeText("\(text)\n")
  }
}
