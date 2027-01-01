import XCTest

/// What the planet shows of what one waits for (docs/spec.md, "While something loads"): the lit part of its orbit, and
/// the planet of a link card. No network.
final class LoadingShareUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// Four of six relays answer the first of several questions in the first seconds of the first start.
  @MainActor
  func testTheFirstStartSaysHowMuchIsThere() {
    for language in ["en", "ja"] {
      XCUIDevice.shared.appearance = language == "en" ? .light : .dark
      let app = launch("account-no-snapshot", in: language == "en" ? .inEnglish() : .inJapanese())
      let line = app.staticTexts.matching(NSPredicate(format: "value == %@", "40%")).firstMatch
      XCTAssertTrue(line.waitForExistence(timeout: 15))
      attach("share-start-\(language)")
      app.terminate()
    }
  }

  /// Two of the pictures say how large they are. A pull hears four relays, and then all.
  @MainActor
  func testPicturesAndAPullSayHowMuchIsThere() throws {
    for kind in ["today", "ring"] {
      XCUIDevice.shared.appearance = kind == "today" ? .light : .dark
      let app = launch("account-pictures", ["-AstrenzaPlanet", kind])
      let boxes = app.buttons.matching(identifier: "row.media")
      XCTAssertTrue(boxes.firstMatch.waitForExistence(timeout: 10))
      XCTAssertTrue(
        boxes.matching(NSPredicate(format: "value == %@", "Loading, 60%")).firstMatch.waitForExistence(timeout: 5))
      XCTAssertTrue(
        boxes.matching(NSPredicate(format: "value == %@", "Loading")).firstMatch.waitForExistence(timeout: 5))
      attach("share-pictures-\(kind)")
      try PullFinger(app: app).pull(through: [PullFinger.Stop(open: 105, name: "lifted")]) { _ in }
      for part in 1...3 {
        attach("share-pull-\(kind)-\(part)")
        usleep(300_000)
      }
      app.terminate()
    }
  }

  /// Of five links one page never comes, one could not be read, one names nothing, and two have a card, one of them from a
  /// page in EUC-JP. The first is as high with the planet as those without (TL-1).
  @MainActor
  func testALinkWhosePageIsComingHasAPlanet() {
    let large = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
    for (name, arguments) in [("light", []), ("dark", []), ("large", large)] {
      XCUIDevice.shared.appearance = name == "dark" ? .dark : .light
      let app = launch("account-late-links", arguments)
      let slow = card(app, "slow.example.com")
      XCTAssertTrue(slow.waitForExistence(timeout: 10))
      XCTAssertEqual(slow.value as? String, "Loading")
      if name != "large" {
        XCTAssertTrue(card(app, "A story from its own site").waitForExistence(timeout: 5))
        for host in ["gone.example.com", "empty.example.com"] {
          XCTAssertEqual(card(app, host).value as? String, "")
          XCTAssertEqual(card(app, host).frame.height, slow.frame.height, accuracy: 0.5)
        }
      }
      attach("link-\(name)")
      let old = card(app, "海辺の喫茶店のマグカップ")
      for _ in 0..<4 where !old.waitForExistence(timeout: 1) { app.swipeUp(velocity: .slow) }
      XCTAssertTrue(old.waitForExistence(timeout: 5))
      attach("link-\(name)-old-encoding")
      app.terminate()
    }
  }

  @MainActor
  private func card(_ app: XCUIApplication, _ words: String) -> XCUIElement {
    app.buttons.matching(identifier: "row.link").matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
  }

  /// Of two pictures half of the first went up.
  @MainActor
  func testAnUploadSaysHowMuchWentUp() {
    for app in [XCUIApplication.inEnglish(), .inJapanese()] {
      _ = launch("account-writer", ["-AstrenzaFixturePicker", "silent"], in: app)
      let (text, address) = (app.descendants(matching: .any)["composer.text"], app.textFields["pictureServer.address"])
      XCTAssertTrue(app.buttons["home.compose"].waitForExistence(timeout: 10))
      app.buttons["home.compose"].tap()
      XCTAssertTrue(text.waitForExistence(timeout: 5))
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
      let pictures = app.descendants(matching: .any).matching(identifier: "composer.picture")
      for count in 0..<2 {
        app.buttons["composer.addPictures"].tap()
        XCTAssertTrue(pictures.element(boundBy: count).waitForExistence(timeout: 10))
      }
      app.buttons["composer.post"].tap()
      XCTAssertTrue(address.waitForExistence(timeout: 5))
      address.typeText("pictures.example.com")
      app.buttons["pictureServer.save"].tap()
      XCTAssertTrue(app.staticTexts["composer.pictureServer"].waitForExistence(timeout: 5))
      app.buttons["composer.post"].tap()
      let line = app.descendants(matching: .any)["composer.uploading"].firstMatch
      XCTAssertTrue(line.waitForExistence(timeout: 5))
      let part = Int((line.value as? String ?? "").dropLast())
      XCTAssertTrue((10...40).contains(part ?? 0), "\(String(describing: line.value))")
      attach("share-upload-\(app.launchArguments[1])")
      app.terminate()
    }
  }

  @MainActor
  private func launch(
    _ fixture: String, _ arguments: [String] = [], in app: XCUIApplication = .inEnglish()
  ) -> XCUIApplication {
    app.launchArguments += ["-AstrenzaAccountFixture", fixture] + arguments
    app.launch()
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
