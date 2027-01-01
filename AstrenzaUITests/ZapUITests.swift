import NostrTestSupport
import XCTest

/// Zaps (docs/spec.md, "Zaps") on the synthetic accounts: the address servers, the wallet and the invoices are made up
/// in the app's own process (`FixtureZaps`). No network, and nothing here can be paid.
final class ZapUITests: XCTestCase {
  private static let note = "Synthetic note 39"
  /// As a wallet shows it. The fixture's takes any key; the secret is the number 5.
  private static let address =
    "nostr+walletconnect://\(TestSigner(label: "wallet-own").publicKey.hex)"
    + "?relay=wss%3A%2F%2Frelay.example.com%2Fwallet&secret=" + String(repeating: "0", count: 63) + "5"

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testAConnectedWalletPaysAZapOnceAndAnUnknownEndIsSaid() {
    let app = launch("account-writer")
    connect(app, attached: "zaps-light")

    let zap = row(app, Self.note).buttons["row.action.zap"]
    zap.tap()
    let send = app.buttons["zap.send"]
    XCTAssertTrue(send.waitForExistence(timeout: 10))
    app.buttons["zap.amount.100"].tap()
    XCTAssertTrue(send.label.contains("100 sats to Example Author"), send.label)
    attach(app, "zaps-light-form")
    send.tap()
    XCTAssertTrue(element(app, "zap.busy").waitForExistence(timeout: 5))
    attach(app, "zaps-light-paying")
    XCTAssertTrue(element(app, "zap.paid").waitForExistence(timeout: 10))
    attach(app, "zaps-light-paid")
    app.buttons["zap.close"].tap()

    // More than the limit is asked about.
    zap.tap()
    XCTAssertTrue(send.waitForExistence(timeout: 10))
    app.buttons["zap.amount.5000"].tap()
    send.tap()
    let question = app.alerts.firstMatch
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    attach(app, "zaps-light-limit")
    question.buttons["Cancel"].tap()

    // The fixture's wallet does not say what became of 500 sats.
    app.buttons["zap.amount.500"].tap()
    send.tap()
    XCTAssertTrue(element(app, "zap.unknown").waitForExistence(timeout: 10))
    attach(app, "zaps-light-unknown")
    app.buttons["zap.close"].tap()
    zap.tap()
    XCTAssertTrue(element(app, "zap.unknown").waitForExistence(timeout: 10))
    XCTAssertTrue(send.waitForNonExistence(timeout: 5), "a second zap is offered while the first may have been paid")
    app.buttons["zap.close"].tap()

    openWalletSettings(app)
    XCTAssertTrue(element(app, "zaps.payment").waitForExistence(timeout: 5))
    attach(app, "zaps-light-settings-unknown")

    // Removing the account would end the way to find out.
    app.navigationBars.buttons.firstMatch.tap()
    let remove = app.buttons["settings.removeAccount"].firstMatch
    for _ in 0..<4 where !remove.exists || !remove.isHittable { app.swipeUp() }
    remove.tap()
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    let text = question.staticTexts.allElementsBoundByIndex.map(\.label).joined()
    XCTAssertTrue(text.contains("Its wallet is disconnected. It is not known yet"), text)
    attach(app, "zaps-light-remove-account")
  }

  /// The invoice for another app, somebody without an address, and who zapped this account.
  @MainActor
  func testWithoutAWalletTheInvoiceIsHandedOver() {
    let app = launch("account-writer")
    let reposted = row(app, "A reposted fixture note")
    XCTAssertTrue(reposted.buttons["row.action.share"].waitForExistence(timeout: 5))
    XCTAssertTrue(
      reposted.buttons["row.action.zap"].waitForNonExistence(timeout: 5), "somebody without an address can be zapped")
    row(app, Self.note).buttons["row.action.zap"].tap()
    let send = app.buttons["zap.send"]
    XCTAssertTrue(send.waitForExistence(timeout: 10))
    send.tap()
    let open = app.buttons["zap.openWallet"]
    XCTAssertTrue(open.waitForExistence(timeout: 10))
    open.tap()
    XCTAssertTrue(element(app, "zap.opensNothing").waitForExistence(timeout: 5))
    attach(app, "zaps-invoice")
  }

  @MainActor
  func testReceivedZapsAreInMentionsAndAPostSaysItsTotal() {
    let app = launch("account")
    let media = app.buttons["row.media"].firstMatch
    for _ in 0..<6 where !media.exists || !media.isHittable { app.swipeUp(velocity: .slow) }
    // Under the avatar, left of the picture.
    media.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: -30, dy: 60)).tap()
    let total = element(app, "post.zaps")
    XCTAssertTrue(total.waitForExistence(timeout: 10))
    XCTAssertEqual(total.label, "2,121 sats in zaps")
    attach(app, "zaps-post-total")

    app.tabBars.buttons["Mentions"].tap()
    let zap = app.buttons["Example Zapper zapped you 21 sats"]
    XCTAssertTrue(app.buttons["row.activity.author"].firstMatch.waitForExistence(timeout: 10))
    for _ in 0..<6 where !zap.exists || !zap.isHittable { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(zap.waitForExistence(timeout: 5))
    attach(app, "zaps-mentions")
  }

  /// The same screens in the dark and with a very large text.
  @MainActor
  func testTheScreensInTheDarkWithALargeText() {
    XCUIDevice.shared.appearance = .dark
    // Also after a failure, which ends the test where it is.
    addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    let app = launch(
      "account-writer", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
    app.buttons["row.action.zap"].firstMatch.tap()
    let send = app.buttons["zap.send"]
    XCTAssertTrue(send.waitForExistence(timeout: 10))
    attach(app, "zaps-dark-form")
    send.tap()
    let open = app.buttons["zap.openWallet"]
    for _ in 0..<4 where !open.waitForExistence(timeout: 3) { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(open.waitForExistence(timeout: 5))
    attach(app, "zaps-dark-invoice")
    app.buttons["zap.close"].tap()
    connect(app, attached: "zaps-dark")
  }

  /// Settings, "Wallet and zaps", from Home.
  @MainActor
  private func openWalletSettings(_ app: XCUIApplication) {
    app.openSettings("zaps")
  }

  /// Pastes the wallet's address there and goes back to Home.
  @MainActor
  private func connect(_ app: XCUIApplication, attached name: String) {
    openWalletSettings(app)
    let field = app.secureTextFields["zaps.address"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    attach(app, "\(name)-wallet-none")
    field.tap()
    field.typeText(Self.address)
    app.buttons["zaps.connect"].tap()
    let wallet = element(app, "zaps.wallet")
    XCTAssertTrue(wallet.waitForExistence(timeout: 10))
    XCTAssertTrue(wallet.label.contains("Example Wallet"), wallet.label)
    attach(app, "\(name)-wallet")
    app.closeSettings()
  }

  @MainActor
  private func launch(_ account: String, _ arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication.inEnglish()
    app.launchArguments += ["-AstrenzaAccountFixture", account] + arguments
    app.launch()
    XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  private func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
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
