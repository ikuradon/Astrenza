import XCTest

/// The planets that turn now and then while something loads (docs/spec.md, "Small surprises"), in screenshots to look
/// at: each named by an argument, as nothing in a test hangs on chance.
final class LoadingPlanetUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() async throws {
    await MainActor.run { XCUIDevice.shared.appearance = .light }
  }

  /// A wait of more than five seconds: the planet opens its eyes.
  @MainActor
  func testAPlanetThatWaitsLongOpensItsEyes() {
    for kind in ["today", "ring"] {
      XCUIDevice.shared.appearance = kind == "today" ? .light : .dark
      let app = launch("account-no-snapshot", kind)
      XCTAssertTrue(app.descendants(matching: .any)["home.discovery"].waitForExistence(timeout: 10))
      film("eyes-\(kind)-before", 1)
      sleep(5)
      film("eyes-\(kind)", 4)
      app.terminate()
    }
  }

  @MainActor
  private func launch(_ fixture: String, _ kind: String) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", fixture, "-AstrenzaPlanet", kind]
    app.launch()
    return app
  }

  @MainActor
  private func film(_ name: String, _ count: Int) {
    for part in 1...count {
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "planet-\(name)-\(part)"
      attachment.lifetime = .keepAlways
      add(attachment)
      usleep(500_000)
    }
  }
}
