import XCTest

/// The settings are a sheet over the tabs, with a page for each thing (docs/spec.md, "Settings").
extension XCUIApplication {
  /// Opens them from the picture at the top left of Home, which is on screen, unless their first page is there already.
  /// `page`: opens that page too, by what follows "settings." in the identifier of the row that leads to it.
  @MainActor
  func openSettings(_ page: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
    let done = buttons["settings.done"]
    if !done.exists {
      let picture = buttons["home.accounts"]
      XCTAssertTrue(picture.waitForExistence(timeout: 10), file: file, line: line)
      picture.tap()
      let entry = buttons["home.settings"]
      XCTAssertTrue(entry.waitForExistence(timeout: 5), file: file, line: line)
      entry.tap()
      XCTAssertTrue(done.waitForExistence(timeout: 10), file: file, line: line)
    }
    guard let page else { return }
    for row in Self.way(to: page) { follow("settings.\(row)", file: file, line: line) }
  }

  /// The pages on the way to one of them, itself last, as `openSettings` names them.
  private static func way(to page: String) -> [String] {
    let first = [
      "unsent", "account", "display", "links", "gestures", "tabs", "composeButton", "alerts", "appIcon", "writing",
      "storage", "dataUse", "advanced", "about",
    ]
    if first.contains(page) { return [page] }
    let above =
      ["diagnostics": ["advanced"], "licences": ["about"], "farSide": ["about"]][page]
      ?? (page.hasPrefix("farSide") ? ["about", "farSide"] : ["account"])
    return above + [page]
  }

  /// Opens one of their pages after the other, and the first page at the end. It goes back only as far as the next page
  /// needs, so the pages stand in the order of their rows. `look` ends on the page it was called on.
  @MainActor
  func walkSettings(
    _ pages: [String], file: StaticString = #filePath, line: UInt = #line, look: @MainActor (String) throws -> Void
  ) rethrows {
    openSettings(file: file, line: line)
    var here: [String] = []
    for page in pages {
      let way = Self.way(to: page)
      let shared = zip(here, way).prefix { $0 == $1 }.count
      for _ in shared..<here.count { navigationBars.buttons.firstMatch.tap() }
      for row in way[shared...] { follow("settings.\(row)", file: file, line: line) }
      here = way
      try look(page)
    }
    // Not by looking whether the first page is there: its "Done" can be in the bar still while the last page comes in.
    for _ in here { navigationBars.buttons.firstMatch.tap() }
    backToSettings(file: file, line: line)
  }

  /// Goes back to their first page.
  @MainActor
  func backToSettings(file: StaticString = #filePath, line: UInt = #line) {
    let done = buttons["settings.done"]
    for _ in 0..<3 where !done.waitForExistence(timeout: 0.3) { navigationBars.buttons.firstMatch.tap() }
    XCTAssertTrue(done.waitForExistence(timeout: 5), file: file, line: line)
  }

  /// Closes them, from any page.
  @MainActor
  func closeSettings(file: StaticString = #filePath, line: UInt = #line) {
    backToSettings(file: file, line: line)
    let done = buttons["settings.done"]
    done.tap()
    XCTAssertTrue(done.waitForNonExistence(timeout: 5), file: file, line: line)
  }

  /// Picks an entry of a picker on the page that is open.
  @MainActor
  func pick(_ entry: String, of picker: String, file: StaticString = #filePath, line: UInt = #line) {
    let button = buttons[picker]
    for _ in 0..<4 where !button.isHittable { swipeUp(velocity: .slow) }
    button.tap()
    // The menu's, not a button with that name under a post behind the settings.
    let format = "label == %@ AND NOT identifier BEGINSWITH 'row.'"
    let choice = buttons.matching(NSPredicate(format: format, entry)).firstMatch
    XCTAssertTrue(choice.waitForExistence(timeout: 5), entry, file: file, line: line)
    choice.tap()
    XCTAssertTrue(choice.waitForNonExistence(timeout: 5), entry, file: file, line: line)
  }

  /// Turns a switch on the page that is open.
  @MainActor
  func turn(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
    let toggle = switches[name].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5), name, file: file, line: line)
    for _ in 0..<4 where !toggle.isHittable { swipeUp(velocity: .slow) }
    let before = toggle.value as? String
    toggle.switches.firstMatch.tap()
    XCTAssertNotEqual(toggle.value as? String, before, name, file: file, line: line)
  }

  /// Taps the row, scrolled to wholly below the bar, which would take the tap, and above the end of the screen. A list
  /// holds only the rows near the screen, so one that is not there is looked for down to the end, then back up.
  @MainActor
  private func follow(_ row: String, file: StaticString, line: UInt) {
    let link = buttons[row].firstMatch
    _ = link.waitForExistence(timeout: 0.5)
    let end = windows.firstMatch.frame.maxY - 30
    var isAtEnd = false
    for turn in 0..<40 {
      if link.exists {
        let isAbove = link.frame.minY < navigationBars.firstMatch.frame.maxY
        if !isAbove, link.isHittable, link.frame.maxY < end { break }
        if isAbove { swipeDown(velocity: .slow) } else { swipeUp(velocity: .slow) }
      } else if isAtEnd {
        swipeDown(velocity: .slow)
      } else {
        // At the end a swipe changes nothing, unless something on the page moves by itself.
        let before = allThatShows
        swipeUp(velocity: .slow)
        isAtEnd = turn > 9 || allThatShows == before
      }
    }
    XCTAssertTrue(link.exists && link.isHittable, "no row \(row)", file: file, line: line)
    link.tap()
    XCTAssertTrue(link.waitForNonExistence(timeout: 5), "\(row) leads nowhere", file: file, line: line)
  }

  @MainActor
  private var allThatShows: NSDictionary? { (try? snapshot())?.dictionaryRepresentation as NSDictionary? }
}

extension XCUIApplication {
  /// "Edit timelines", the last entry in the menu of Home's title: with large text it is below the menu's end.
  @MainActor
  func editTimelines() {
    buttons["home.timeline"].tap()
    let entry = buttons["timelines.edit"]
    for _ in 0..<4 where !(entry.waitForExistence(timeout: 2) && entry.isHittable) {
      collectionViews.allElementsBoundByIndex.last?.swipeUp()
    }
    entry.tap()
  }

  /// Scrolls the open menu to an entry near its end, which the phone's height may cut off.
  @MainActor
  func reachInMenu(_ entry: String, file: StaticString = #filePath, line: UInt = #line) {
    let button = buttons[entry]
    for _ in 0..<3 where !(button.waitForExistence(timeout: 3) && button.isHittable) {
      collectionViews.allElementsBoundByIndex.last?.swipeUp()
    }
    XCTAssertTrue(button.waitForExistence(timeout: 5), entry, file: file, line: line)
  }

  /// Closes the menu of a long press, which has `entry`, with a tap at the right edge, beside it and the lifted post.
  @MainActor
  func closeMenu(with entry: String, file: StaticString = #filePath, line: UInt = #line) {
    coordinate(withNormalizedOffset: CGVector(dx: 0.985, dy: 0.5)).tap()
    XCTAssertTrue(buttons[entry].waitForNonExistence(timeout: 5), "the menu stays", file: file, line: line)
  }

  /// Waits for the web page that opens over the app, does `reading`, and closes it, by its button or with a swipe from
  /// the left edge.
  @MainActor
  func closePage(
    bySwipe: Bool = false, file: StaticString = #filePath, line: UInt = #line, reading: @MainActor () -> Void = {}
  ) {
    // iOS draws the page's bar, in the language of the phone and not the app's: its first button closes it.
    let bar = descendants(matching: .any)["TopBrowserBar"].firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout: 10), "the page did not open over the app", file: file, line: line)
    reading()
    XCTAssertTrue(bar.exists, "the page is closed already", file: file, line: line)
    // By its place: the page is another process's, and a tap on the element does not get there. One while the page still
    // comes in does nothing.
    let cross = bar.buttons.firstMatch.frame
    let corner = windows.firstMatch.coordinate(withNormalizedOffset: .zero)
    for _ in 0..<3 where bar.exists {
      if bySwipe {
        swipeFromEdge()
      } else {
        corner.withOffset(CGVector(dx: cross.midX, dy: cross.midY)).tap()
      }
      _ = bar.waitForNonExistence(timeout: 3)
    }
    XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "the page does not close", file: file, line: line)
  }

  /// A finger that comes in over the left edge and goes across the screen. `givenUp`: it stops on the way and is lifted.
  @MainActor
  func swipeFromEdge(givenUp: Bool = false) {
    let edge = windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.6))
      .withOffset(CGVector(dx: 1, dy: 0))
    let end = windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: givenUp ? 0.35 : 0.9, dy: 0.6))
    edge.press(
      forDuration: 0.05, thenDragTo: end, withVelocity: givenUp ? .slow : .default, thenHoldForDuration: givenUp ? 1 : 0
    )
  }
}
