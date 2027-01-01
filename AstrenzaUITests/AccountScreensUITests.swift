import XCTest

/// The entry, and two accounts on one device, on the synthetic fixture (`-AstrenzaAccountFixture`, debug builds). No
/// network; the store holds synthetic posts only. Each screen is attached as a screenshot.
final class AccountScreensUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func launch(_ fixture: String) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    app.launch()
    return app
  }

  /// The first element whose label contains the text (SwiftUI may combine a row into one element).
  @MainActor
  func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @MainActor
  func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor
  func testEntryFindsTheAccountAndStartsReadOnly() {
    let app = launch("entry")
    let field = app.textFields["entry.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["entry.lookUp"].isEnabled)
    field.tap()
    field.typeText("reader@example.com")
    app.buttons["entry.lookUp"].tap()
    let confirm = app.buttons["entry.confirm"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "Example Reader").waitForExistence(timeout: 5))
    XCTAssertTrue(element(app, containing: "Follows 120").waitForExistence(timeout: 5))
    attach(app, "entry-found")
    confirm.tap()
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    attach(app, "home")
  }
}

// MARK: - Several accounts

extension AccountScreensUITests {
  /// The second account of `account-two`: it has no profile, so its key stands for its name.
  private static let second = "npub10xlxvlh"

  @MainActor
  private func switchAccount(_ app: XCUIApplication, to name: String, attached: String? = nil) {
    app.buttons["home.accounts"].tap()
    let account = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@ AND identifier != %@", name, "home.accounts")
    ).firstMatch
    XCTAssertTrue(account.waitForExistence(timeout: 5))
    if let attached { attach(app, attached) }
    account.tap()
    XCTAssertTrue(
      app.buttons["home.accounts"].wait(for: \.shownName, toContain: name, timeout: 5), "\(name) is not shown")
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
  }

  /// The other account opens at its own place, and the first one comes back to the post that was being read. The sheet
  /// that adds an account opens one of this device too, which is not looked up again.
  @MainActor
  func testSwitchingToAnotherAccountAndBackKeepsThePlace() throws {
    let app = launch("account-two")
    let list = app.descendants(matching: .any)["timeline.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    let first = app.buttons["home.accounts"].shownName
    let newest = element(app, containing: "Synthetic note 39:")
    XCTAssertTrue(newest.waitForExistence(timeout: 5))
    attach(app, "accounts-home")
    list.swipeUp()
    list.swipeUp(velocity: .slow)
    XCTAssertFalse(newest.isHittable)
    let read = try XCTUnwrap(postRead(list))
    switchAccount(app, to: Self.second, attached: "accounts-menu")
    XCTAssertTrue(newest.waitForExistence(timeout: 5))
    XCTAssertTrue(newest.isHittable, "the other account opened at the first one's place")
    attach(app, "accounts-second")
    switchAccount(app, to: first)
    let post = element(app, containing: read.text)
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    XCTAssertEqual(post.frame.minY, read.minY, accuracy: 1)

    app.buttons["home.accounts"].tap()
    app.buttons["Add an account"].tap()
    let field = app.textFields["entry.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d\n")
    let open = app.buttons["entry.open"]
    XCTAssertTrue(open.waitForExistence(timeout: 5))
    attach(app, "accounts-entry-listed")
    open.tap()
    XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.accounts"].wait(for: \.shownName, toContain: Self.second, timeout: 5))
  }

  /// The topmost post wholly in the list: the start of its text, and where that is.
  @MainActor
  private func postRead(_ list: XCUIElement) -> (text: String, minY: CGFloat)? {
    let texts = list.descendants(matching: .staticText)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Synthetic note ")).allElementsBoundByIndex
    let top = texts.map { ($0.label, $0.frame) }.filter { list.frame.contains($0.1) && $0.1.minY > 120 }
      .min { $0.1.minY < $1.1.minY }
    guard let top, let colon = top.0.firstIndex(of: ":") else { return nil }
    return (String(top.0[...colon]), top.1.minY)
  }
}

extension XCUIElement {
  /// The account the switcher says is shown.
  fileprivate var shownName: String { value as? String ?? "" }

  /// Waits until the text at `path` holds `part`.
  fileprivate func wait(for path: KeyPath<XCUIElement, String>, toContain part: String, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if exists, self[keyPath: path].contains(part) { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    return false
  }
}
