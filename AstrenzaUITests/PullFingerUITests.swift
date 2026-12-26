import XCTest

/// A pull follows the finger, and only one lifted beyond the threshold asks (docs/spec.md, "A pull"). On synthetic
/// accounts, no network.
final class PullFingerUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// What the finger does from nothing to beyond the threshold and back.
  private static let stops = [
    (9, "1-a-tenth"), (42, "2-half"), (76, "3-nine-tenths"), (110, "4-beyond"), (42, "5-back"),
  ].map { PullFinger.Stop(open: $0.0, name: $0.1) }

  @MainActor
  func testAPullThatGoesBackAsksNobodyAndOneThatIsLiftedAsks() throws {
    let app = launch("account-nothing-new", drawing: "orbit")
    let first = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Synthetic note 39'"))
      .firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    let place = first.frame.minY
    let line = app.staticTexts["list.pullLine"]
    try PullFinger(app: app).pull(through: Self.stops) { _ in }
    XCTAssertFalse(line.waitForExistence(timeout: 3), "a pull that went back asked")
    XCTAssertEqual(first.frame.minY, place, accuracy: 1, "the list is not back in its place")
    try PullFinger(app: app).pull(through: Array(Self.stops.prefix(4))) { _ in }
    XCTAssertTrue(line.waitForExistence(timeout: 10), "a lifted pull asked nobody")
    XCTAssertEqual(line.label, "Nothing new")
    XCTAssertTrue(line.waitForNonExistence(timeout: 15))
    XCTAssertEqual(first.frame.minY, place, accuracy: 1, "the list is not back in its place")
  }

  /// The settings are a sheet, which a finger moves too.
  @MainActor
  func testAPullInASheetMovesTheListAndNotTheSheet() throws {
    let app = launch("account", drawing: "orbit")
    app.openSettings("dataUse")
    let total = app.descendants(matching: .any)["dataUse.total"].firstMatch
    XCTAssertTrue(total.waitForExistence(timeout: 10))
    sleep(1)
    let (bar, place) = (app.navigationBars["Data use"].frame.minY, total.frame.minY)
    try PullFinger(app: app).pull(through: Array(Self.stops.suffix(2))) { stop in
      attach("pull-sheet-\(stop.name)")
      XCTAssertEqual(app.navigationBars["Data use"].frame.minY, bar, accuracy: 1, "the sheet moved")
      XCTAssertGreaterThan(total.frame.minY, place + 20, "the list did not move")
    }
  }

  /// Every drawing of a pull, in light and dark and over a white header image, and the one for "Reduce Motion".
  @MainActor
  func testTheDrawingsOfAPull() throws {
    for drawing in ["orbit", "sunrise", "cells", "sling", "calm"] {
      let app = launch("account-banners", drawing: drawing)
      try film(app, "\(drawing)-light")
      if drawing == "calm" { continue }
      app.descendants(matching: .any)["timeline.unreadPill"].tap()
      XCUIDevice.shared.appearance = .dark
      try film(app, "\(drawing)-dark")
      XCUIDevice.shared.appearance = .light
      app.buttons.matching(identifier: "row.name").matching(NSPredicate(format: "label CONTAINS 'Example Author 3'"))
        .firstMatch.tap()
      XCTAssertTrue(app.descendants(matching: .any)["profile.header"].waitForExistence(timeout: 10))
      try film(app, "\(drawing)-header")
      app.terminate()
    }
  }

  /// Pulls through every stop and beyond the threshold again, lifts, and waits until the list stands still.
  @MainActor
  private func film(_ app: XCUIApplication, _ name: String) throws {
    sleep(1)
    try PullFinger(app: app).pull(through: Self.stops + [PullFinger.Stop(open: 100, name: "6-again")]) {
      attach("pull-\(name)-\($0.name)")
    }
    usleep(150_000)
    attach("pull-\(name)-7-running")
    sleep(1)
    attach("pull-\(name)-8-open")
    sleep(6)
    attach("pull-\(name)-9-after")
  }

  @MainActor
  private func launch(_ fixture: String, drawing: String) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture, "-AstrenzaPullDrawing", drawing]
    app.launch()
    XCTAssertTrue(app.buttons["row.name"].firstMatch.waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func attach(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
