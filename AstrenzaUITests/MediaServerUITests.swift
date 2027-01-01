import XCTest

/// The preview server (docs/spec.md, "Preview server") on the fixture accounts, with a made-up server in the app
/// (`FixtureMediaMode`). No network.
final class MediaServerUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testAnAccountSignsInAndTriesAPicture() {
    let app = launch("account-writer-media-server")
    openPreviewServer(app)
    attach(app, "media-server-none")
    connect(app)
    XCTAssertTrue(app.buttons["mediaServer.signIn"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["mediaServer.copyKey"].waitForExistence(timeout: 5))
    attach(app, "media-server-before")
    app.buttons["mediaServer.signIn"].tap()
    XCTAssertTrue(element(app, "mediaServer.until").waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["mediaServer.signIn"].waitForNonExistence(timeout: 5))
    app.buttons["mediaServer.try"].tap()
    let weight = app.staticTexts["mediaServer.weight"]
    XCTAssertTrue(weight.waitForExistence(timeout: 10))
    XCTAssertEqual(weight.label, "312 kB instead of 3.1 MB")
    attach(app, "media-server-after")

    let disconnect = app.buttons["mediaServer.disconnect"]
    for _ in 0..<4 where !disconnect.isHittable { app.swipeUp() }
    attach(app, "media-server-after-end")
    disconnect.tap()
    app.buttons.matching(NSPredicate(format: "label == 'Disconnect' AND identifier != 'mediaServer.disconnect'"))
      .firstMatch.tap()
    XCTAssertTrue(app.textFields["mediaServer.address"].waitForExistence(timeout: 5))
  }

  /// An account that only reads cannot sign: its phone's key goes to whoever runs the server.
  @MainActor
  func testAnAccountThatOnlyReadsCopiesThePhonesKey() {
    for look in Self.looks {
      let app = launch("account-media-server", look)
      openPreviewServer(app)
      attach(app, "media-server-none-\(look.name)")
      connect(app)
      let copy = app.buttons["mediaServer.copyKey"]
      XCTAssertTrue(copy.waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["mediaServer.signIn"].waitForNonExistence(timeout: 5))
      attach(app, "media-server-not-on-the-list-\(look.name)")
    }
  }

  /// Pictures come without a tap; the one the server could not get shows Load, and the tap brings it from its site.
  @MainActor
  func testPicturesComeOnMobileDataWithoutATap() {
    for look in Self.looks {
      let app = launch("account-media-server-mobile", look)
      XCTAssertTrue(app.buttons["row.media"].firstMatch.waitForExistence(timeout: 10))
      let load = app.buttons["Load"].firstMatch
      for _ in 0..<4 where !(load.exists && load.isHittable) { app.swipeUp(velocity: .slow) }
      XCTAssertTrue(load.waitForExistence(timeout: 5))
      attach(app, "media-server-mobile-\(look.name)")
      guard look.name == "light" else { continue }
      XCTAssertEqual(app.buttons.matching(identifier: "Load").count, 1)
      load.tap()
      XCTAssertTrue(load.waitForNonExistence(timeout: 5))
      attach(app, "media-server-mobile-loaded")
      app.buttons["row.media"].firstMatch.tap()
      XCTAssertTrue(app.images["media.viewer.picture"].waitForExistence(timeout: 5))
      // The original takes the small copy's place.
      sleep(2)
      attach(app, "media-server-full-screen")
    }
  }

  /// The cards come from the server without a tap, on mobile data too. The page it could not read waits for one, and is
  /// read by this phone. The settings say how much came through, and to the server's owner how much it sent in all.
  @MainActor
  func testLinkCardsComeFromTheServerAndItSaysHowMuchItSent() {
    for look in Self.looks {
      let app = launch("account-media-server-links", look)
      XCTAssertTrue(card(app, "The harbour at night").waitForExistence(timeout: 10))
      // Its picture comes after it.
      sleep(1)
      attach(app, "media-server-links-\(look.name)")
      let old = card(app, "海辺の散歩道")
      for _ in 0..<4 where !old.exists { app.swipeUp(velocity: .slow) }
      XCTAssertTrue(old.waitForExistence(timeout: 5))
      attach(app, "media-server-links-old-page-\(look.name)")
      let load = app.buttons["Load preview"].firstMatch
      for _ in 0..<4 where !(load.exists && load.isHittable) { app.swipeUp(velocity: .slow) }
      XCTAssertTrue(load.waitForExistence(timeout: 5))
      XCTAssertEqual(app.buttons.matching(identifier: "Load preview").count, 1)
      load.tap()
      XCTAssertTrue(card(app, "A story from its own site").waitForExistence(timeout: 5))
      XCTAssertTrue(load.waitForNonExistence(timeout: 5))
      attach(app, "media-server-links-read-here-\(look.name)")

      app.openSettings("mediaServer")
      for (part, last) in [("usage", "month"), ("total", "cache")] {
        let row = element(app, "mediaServer.\(part).\(last)")
        for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.isHittable)
        attach(app, "media-server-\(part)-\(look.name)")
      }
    }
  }

  /// The posts say nothing of their pictures, and none of them is there: the boxes have the shape and the blurred colours
  /// that the server knew, and so has the full screen.
  @MainActor
  func testBoxesHaveTheirShapeBeforeThePictureIsThere() {
    for look in Self.looks {
      let app = launch("account-media-server-facts", look)
      let box = app.buttons["row.media"].firstMatch
      XCTAssertTrue(box.waitForExistence(timeout: 10))
      let isWide = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in abs(box.frame.width / box.frame.height - 16.0 / 9) < 0.05 }, object: nil)
      XCTAssertEqual(XCTWaiter().wait(for: [isWide], timeout: 10), .completed, "\(box.frame)")
      attach(app, "media-server-facts-\(look.name)")
      box.tap()
      let viewer = app.descendants(matching: .any)["media.viewer"]
      XCTAssertTrue(viewer.waitForExistence(timeout: 5))
      sleep(1)
      attach(app, "media-server-facts-full-screen-\(look.name)")
      viewer.tap()
      app.buttons["media.viewer.close"].tap()
      XCTAssertTrue(viewer.waitForNonExistence(timeout: 5))
      let card = card(app, "The harbour at night")
      for _ in 0..<4 where !(card.exists && card.isHittable) { app.swipeUp(velocity: .slow) }
      XCTAssertTrue(card.waitForExistence(timeout: 5))
      attach(app, "media-server-facts-card-\(look.name)")
    }
  }

  /// The boxes offer their load, and Home says one line, which leads to the settings and can be put away.
  @MainActor
  func testAServerThatFailsIsSaidOnce() {
    for look in Self.looks {
      let app = launch("account-media-server-fails", look)
      let line = app.buttons["home.mediaServer"]
      XCTAssertTrue(line.waitForExistence(timeout: 15))
      XCTAssertTrue(app.buttons["Load"].firstMatch.waitForExistence(timeout: 5))
      attach(app, "media-server-fails-\(look.name)")
      guard look.name == "light" else { continue }
      line.tap()
      XCTAssertTrue(element(app, "mediaServer.said").waitForExistence(timeout: 5))
      attach(app, "media-server-fails-settings")
      app.navigationBars.buttons.firstMatch.tap()
      let close = app.buttons["home.mediaServer.close"]
      XCTAssertTrue(close.waitForExistence(timeout: 5))
      close.tap()
      XCTAssertTrue(line.waitForNonExistence(timeout: 5))
      app.openSettings()
      let account = app.buttons["settings.account"]
      XCTAssertTrue(account.label.contains("preview server"), account.label)
      attach(app, "media-server-fails-account")
      app.openSettings("account")
      attach(app, "media-server-fails-row")
    }
  }

  private struct Look {
    let name: String
    var appearance = XCUIDevice.Appearance.light
    var size: String?
  }

  private static let looks = [
    Look(name: "light"), Look(name: "dark", appearance: .dark),
    Look(name: "large", size: "UICTContentSizeCategoryAccessibilityXL"),
  ]

  @MainActor
  private func launch(_ fixture: String, _ look: Look = Look(name: "light")) -> XCUIApplication {
    XCUIDevice.shared.appearance = look.appearance
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture]
    if let size = look.size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
    return app
  }

  @MainActor
  private func openPreviewServer(_ app: XCUIApplication) {
    app.openSettings("mediaServer")
    XCTAssertTrue(app.textFields["mediaServer.address"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func connect(_ app: XCUIApplication) {
    let address = app.textFields["mediaServer.address"]
    address.tap()
    address.typeText("pictures.example.com\n")
  }

  @MainActor
  private func card(_ app: XCUIApplication, _ words: String) -> XCUIElement {
    app.buttons.matching(identifier: "row.link").matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
  }

  @MainActor
  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  @MainActor
  private func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
