import XCTest

extension HomeTimelineUITests {
  /// Scrolling down past the stored posts brings older ones from the sync, page after page, without a tap (H8): the
  /// fixture stores forty posts, and its sync holds two days of older ones.
  @MainActor
  func testOlderPostsLoadByThemselvesAsTheReaderScrollsDown() {
    let app = launch("account")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Synthetic note 39").waitForExistence(timeout: 10))
    // One of ten posts, more than a swipe passes, several of the sync's answers down.
    let older = element(app, containing: "Synthetic note 503")
    for _ in 0..<60 where !older.exists { list.swipeUp(velocity: .slow) }
    attach(app, "older-posts")
    XCTAssertTrue(older.waitForExistence(timeout: 5), "the older posts never loaded")
  }
}
