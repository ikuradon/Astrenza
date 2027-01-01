import XCTest

/// The account screens on the synthetic fixture (`-AstrenzaAccountFixture`, debug builds): the entry, Home, the
/// settings and relay diagnostics. No network; the store holds synthetic posts only. Each screen is attached as a
/// screenshot.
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

  /// Swipes up until the element is on screen (forms and lists load their rows lazily).
  @MainActor
  func scroll(_ app: XCUIApplication, to element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp() }
    XCTAssertTrue(element.waitForExistence(timeout: 5), file: file, line: line)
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

  @MainActor
  func testAnUnknownAddressShowsAProblemWithoutTheAddress() {
    let app = launch("entry")
    let field = app.textFields["entry.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText("nobody@example.com")
    app.buttons["entry.lookUp"].tap()
    let problems = app.descendants(matching: .any).matching(identifier: "entry.problem")
    XCTAssertTrue(problems.firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "does not know this name").waitForExistence(timeout: 5))
    // The label and its icon carry the identifier; neither repeats the address.
    for problem in problems.allElementsBoundByIndex {
      XCTAssertFalse(problem.label.contains("nobody"))
      XCTAssertFalse(problem.label.contains("example.com"))
    }
    attach(app, "entry-problem")
  }

  /// The entry's status cards: the loading card while discovery reads the account's lists (the fixture holds it there)
  /// and the problem card. At the default text size and at an accessibility size, each card is one accessibility
  /// element that reads its text, centered in the row, and everything drawn in it is centered line by line: the spinner
  /// or icon on top, then each line of the text. At the accessibility size the text wraps into lines of different
  /// widths, so text aligned to the leading edge would put the shorter line off center.
  @MainActor
  func testTheStatusCardsAreCentered() {
    let cards = [
      (
        fixture: "entry-pending", address: "reader@example.com", id: "entry.status",
        text: "Reading the account's lists…"
      ),
      (
        fixture: "entry", address: "nobody@example.com", id: "entry.problem",
        text: "The NIP-05 server does not know this name."
      ),
    ]
    for size in ["default", "UICTContentSizeCategoryAccessibilityXL"] {
      for card in cards {
        let name = "\(card.id)-\(size)"
        let app = XCUIApplication.inEnglish()
        app.launchArguments += ["-AstrenzaAccountFixture", card.fixture]
        if size != "default" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
        app.launch()
        let field = app.textFields["entry.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        // Return submits the lookup and puts the keyboard away.
        field.typeText("\(card.address)\n")
        let elements = app.descendants(matching: .any).matching(identifier: card.id)
        XCTAssertTrue(elements.firstMatch.waitForExistence(timeout: 10), name)
        scroll(app, to: elements.firstMatch)
        // On a short screen the card can be hittable while part of it is still below the fold.
        for _ in 0..<5 where !app.windows.firstMatch.frame.contains(elements.firstMatch.frame) { app.swipeUp() }
        attach(app, "entry-\(name)")
        XCTAssertEqual(elements.count, 1, name)
        let element = elements.firstMatch
        XCTAssertEqual(element.label, card.text, name)
        let screen = app.windows.firstMatch.frame
        XCTAssertEqual(element.frame.midX, screen.midX, accuracy: 2, name)
        XCTAssertTrue(screen.contains(element.frame), name)

        let lines = Self.inkLines(in: element.screenshot().image, pointWidth: element.frame.width)
        let middle = element.frame.width / 2
        // The spinner or icon on top, then the text: one line, or more where it wraps. At the accessibility size the
        // text wraps on a phone; a card as wide as an iPad's may hold it on one line.
        let wraps = size != "default" && element.frame.width < 500
        XCTAssertGreaterThanOrEqual(lines.count, wraps ? 3 : 2, "\(name): \(lines)")
        XCTAssertLessThan(lines.first?.width ?? .infinity, 60, "\(name): the spinner or icon comes first: \(lines)")
        for line in lines {
          XCTAssertEqual(line.midX, middle, accuracy: 6, "\(name): every line is centered: \(lines)")
        }
        if wraps {
          // The check above has teeth only when a line of the text is clearly shorter than the longest.
          let widths = lines.dropFirst().map(\.width)
          XCTAssertGreaterThan((widths.max() ?? 0) - (widths.min() ?? 0), 40, "\(name): \(lines)")
        }
      }
    }
  }

  /// The extent, in points, of each band of rows drawn in an element's screenshot, top to bottom: a spinner, an icon or
  /// a line of text. Pixels that differ from the background (taken at the top middle) are ink; rows of ink less than
  /// 3 pt apart belong to one band. A margin at each side and at the top and bottom is left out, where a cell's rounded
  /// corners show the page behind it.
  nonisolated static func inkLines(in image: UIImage, pointWidth: CGFloat) -> [InkLine] {
    guard let cgImage = image.cgImage, pointWidth > 0, let pixels = rgba(cgImage) else { return [] }
    let width = cgImage.width
    let height = cgImage.height
    let scale = CGFloat(width) / pointWidth
    let margin = Int(16 * scale)
    let edge = Int(4 * scale)
    // The spinner's spokes leave blank rows of a pixel or so; lines of text are farther apart.
    let gap = CGFloat(Int(3 * scale))
    guard width > 2 * margin, height > 2 * edge else { return [] }
    let background = (width * edge + width / 2) * 4
    func isInk(_ x: Int, _ y: Int) -> Bool {
      let offset = (y * width + x) * 4
      let difference = (0..<3).reduce(0) { $0 + abs(Int(pixels[offset + $1]) - Int(pixels[background + $1])) }
      return difference > 60
    }
    var bands: [InkLine] = []
    for y in edge..<(height - edge) {
      let ink = (margin..<(width - margin)).filter { isInk($0, y) }
      guard let first = ink.first, let last = ink.last else { continue }
      let row = InkLine(minX: CGFloat(first), maxX: CGFloat(last + 1), minY: CGFloat(y), maxY: CGFloat(y + 1))
      if let band = bands.last, row.minY - band.maxY < gap {
        bands[bands.count - 1] = band.union(row)
      } else {
        bands.append(row)
      }
    }
    return bands.map { $0.scaled(by: 1 / scale) }
  }

  /// The image's pixels, 4 bytes each (red, green, blue, alpha), row by row from the top.
  nonisolated static func rgba(_ image: CGImage) -> [UInt8]? {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
          bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    return drawn ? pixels : nil
  }

  @MainActor
  func testSettingsValidateTheBootstrapRelaysAndDiagnosticsOpen() {
    let app = launch("account")
    XCTAssertTrue(app.descendants(matching: .any)["timeline.list"].waitForExistence(timeout: 10))
    app.openSettings("reading")
    XCTAssertTrue(app.switches["settings.limitsRelays"].waitForExistence(timeout: 10))
    attach(app, "settings")
    let newRelay = app.textFields["settings.newRelay"]
    scroll(app, to: newRelay)
    newRelay.tap()
    newRelay.typeText("https://relay.example.com")
    attach(app, "settings-typed")
    XCTAssertTrue(app.buttons["settings.addRelay"].isHittable, "the keyboard covers the field")
    app.buttons["settings.addRelay"].tap()
    let problem = element(app, containing: "not a usable relay")
    XCTAssertTrue(problem.waitForExistence(timeout: 5))
    // Save tries to add it too, and saves nothing without it.
    app.buttons["settings.save"].tap()
    XCTAssertTrue(problem.waitForExistence(timeout: 5))
    XCTAssertEqual(newRelay.value as? String, "https://relay.example.com")
    attach(app, "settings-problem")
    // The keyboard stays up for the entry to be corrected, and the reason is not under it.
    XCTAssertTrue(problem.isHittable, "the keyboard covers the reason")
    app.backToSettings()
    app.openSettings("diagnostics")
    XCTAssertTrue(element(app, containing: "Newest events").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, containing: "110 of 120 follows covered (92%)").waitForExistence(timeout: 5))
    attach(app, "diagnostics")
    let degraded = element(app, containing: "relay.example.net")
    scroll(app, to: degraded)
    attach(app, "diagnostics-degraded")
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

  /// The other account opens at its own place, and the first one comes back to the post that was being read.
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

  /// Adding one is a sheet over the account shown; one that is on the device is not looked up again.
  @MainActor
  func testAnAccountOfThisDeviceIsOpenedFromTheEntrySheet() {
    let app = launch("account-two")
    XCTAssertTrue(app.buttons["home.accounts"].waitForExistence(timeout: 10))
    app.buttons["home.accounts"].tap()
    app.buttons["Add an account"].tap()
    let field = app.textFields["entry.field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    attach(app, "accounts-entry")
    app.buttons["entry.cancel"].tap()
    XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    app.buttons["home.accounts"].tap()
    app.buttons["Add an account"].tap()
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

  /// From the account's page, and from the list while it is edited.
  @MainActor
  func testRemovingAnAccountAsksFirst() {
    let app = launch("account-two")
    app.openSettings()
    let accounts = app.buttons.matching(identifier: "settings.account")
    XCTAssertEqual(accounts.count, 2)
    accounts.element(boundBy: 1).tap()
    let remove = app.buttons.matching(identifier: "settings.removeAccount")
      .matching(NSPredicate(format: "label CONTAINS %@", Self.second)).firstMatch
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    remove.tap()
    let question = app.alerts.firstMatch
    XCTAssertTrue(question.waitForExistence(timeout: 5))
    attach(app, "accounts-remove")
    question.buttons["Cancel"].tap()
    app.backToSettings()
    XCTAssertEqual(accounts.count, 2)
    app.buttons["settings.edit"].tap()
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    remove.tap()
    question.buttons["Remove"].tap()
    XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
    XCTAssertEqual(accounts.count, 1)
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

/// A band of rows drawn in a screenshot: its extent.
struct InkLine: CustomStringConvertible {
  let minX: CGFloat
  let maxX: CGFloat
  let minY: CGFloat
  let maxY: CGFloat
  var width: CGFloat { maxX - minX }
  var midX: CGFloat { (minX + maxX) / 2 }
  var description: String {
    "x \(Int(minX.rounded()))–\(Int(maxX.rounded())) y \(Int(minY.rounded()))–\(Int(maxY.rounded()))"
  }

  func union(_ other: InkLine) -> InkLine {
    InkLine(
      minX: min(minX, other.minX), maxX: max(maxX, other.maxX), minY: min(minY, other.minY),
      maxY: max(maxY, other.maxY))
  }

  func scaled(by factor: CGFloat) -> InkLine {
    InkLine(minX: minX * factor, maxX: maxX * factor, minY: minY * factor, maxY: maxY * factor)
  }
}
