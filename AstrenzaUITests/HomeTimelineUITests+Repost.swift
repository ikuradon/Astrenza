import XCTest

extension HomeTimelineUITests {
  /// Decision 0002, "Reposts": the fixture's repost, below the newest note and its picture note, draws the note it
  /// reposts as a full post below the reposter's strip.
  @MainActor
  func testARepostDrawsItsNoteBelowTheStrip() {
    let app = launch("account")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    let strip = list.buttons.matching(identifier: "row.repost.strip").firstMatch
    XCTAssertTrue(strip.waitForExistence(timeout: 10), "no repost strip")
    XCTAssertFalse((strip.value as? String ?? "").isEmpty, "the strip shows no time of the repost")
    let note = element(app, containing: "A reposted fixture note")
    XCTAssertTrue(note.waitForExistence(timeout: 5), "the reposted note is not drawn")
    XCTAssertGreaterThan(note.frame.minY, strip.frame.maxY, "the note is not below the strip")
    attach(app, "home-repost")
  }
}
