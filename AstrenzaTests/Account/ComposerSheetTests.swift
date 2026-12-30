import SwiftUI
import Testing

@testable import Astrenza

/// How high the composer stands (docs/spec.md, "The composer"), without a screen: what is in it, the keyboard and the
/// hand say it.
@MainActor
struct ComposerSheetTests {
  /// With the keyboard there, and one line of text.
  private func sheet() -> ComposerSheet {
    let sheet = ComposerSheet()
    sheet.measured(end: 540, hasKeyboard: true)
    sheet.measured(text: 38)
    return sheet
  }

  @Test func itGrowsWithWhatIsWrittenAndDoesNotShrink() {
    let sheet = sheet()
    let low = sheet.height
    sheet.measured(text: 60)
    #expect(sheet.height == low, "there is room for that")
    sheet.measured(text: 170)
    let grown = sheet.height
    #expect(grown > low + 60 && !sheet.isFull)
    sheet.measured(.pictures, 112)
    #expect(sheet.height == grown + 112)
    sheet.measured(.pictures, 0)
    sheet.measured(text: 38)
    #expect(sheet.height == grown + 112, "it shrank under the writer's hands")
    sheet.measured(text: 2_000)
    #expect(sheet.isFull && sheet.height == sheet.most)
  }

  @Test func whatTheHandChoseCounts() {
    let sheet = sheet()
    let low = sheet.height
    #expect(sheet.pull(down: true) == .closes)
    sheet.pulled(by: -100)
    #expect(sheet.height == low + 100)
    sheet.letGo(speed: 0)
    #expect(sheet.isFull && sheet.hasRoom)
    // The keyboard goes and comes back.
    sheet.measured(end: 840, hasKeyboard: false)
    #expect(sheet.isFull && sheet.height == sheet.most)
    sheet.measured(end: 540, hasKeyboard: true)
    #expect(sheet.pull(down: true) == .moves)
    sheet.pulled(by: 100)
    sheet.letGo(speed: 0)
    #expect(sheet.height == low && !sheet.hasRoom)
    sheet.measured(text: 2_000)
    #expect(sheet.height == low, "low is what the hand chose")
    sheet.measured(.quote, 150)
    #expect(sheet.height == low + 150, "three lines to write in are always there")
  }

  /// The parts of a full sheet are pressed together and say so: it must not go low for that, and full again there.
  @Test func aFullSheetStaysFullWhenItsPartsArePressed() {
    let sheet = sheet()
    sheet.choose(.low)
    sheet.measured(.quote, 400)
    #expect(sheet.isFull && !sheet.canMove && sheet.hasRoom)
    sheet.measured(.quote, 120)
    #expect(sheet.isFull)
    sheet.measured(.quote, 0)
    #expect(!sheet.isFull)
  }
}
