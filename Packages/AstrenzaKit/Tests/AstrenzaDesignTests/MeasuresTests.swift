import AstrenzaDesign
import Foundation
import Testing

struct MeasuresTests {
  @Test func noTextIsSmallerThanElevenPoints() {
    for letters in Letters.allCases { #expect(letters.size >= 11, "\(letters)") }
  }

  @Test func nothingToTapIsSmallerThanTwentyEightPoints() {
    for tap in Tap.allCases { #expect(tap.side >= 28, "\(tap)") }
  }

  /// Small letters need 4.5:1, signs 3:1.
  @Test func wordsAndSignsStandOutFromEveryGround() {
    let words = Meaning.allCases.map { ("\($0) text", $0.text) } + [("grey", .textSecondary), ("like text", .likeText)]
    let signs = Meaning.allCases.map { ("\($0) sign", $0.sign) } + [("like sign", .likeSign)]
    for isDark in [false, true] {
      for (ground, colour) in Grounds.all(isDark: isDark) {
        for (shades, least) in [(words, 4.5), (signs, 3)] {
          for (name, shade) in shades {
            for isStrong in [false, true] {
              let ratio = Contrast.between(Contrast.parts(shade.value(isDark: isDark, isStrong: isStrong)), colour)
              #expect(ratio >= least, "\(name) on \(ground), dark: \(isDark), strong: \(isStrong)")
            }
          }
        }
      }
    }
  }

  @Test func whiteWordsStandOutFromWhatIsUnderThem() {
    for (name, shade) in Meaning.allCases.map({ ("\($0)", $0.fill) }) + Accent.allCases.map({ ("\($0)", $0.fill) }) {
      for (isDark, isStrong) in [(false, false), (false, true), (true, false), (true, true)] {
        let fill = Contrast.parts(shade.value(isDark: isDark, isStrong: isStrong))
        #expect(Contrast.between(Contrast.parts(0xFFFFFF), fill) >= 4.5, "\(name)")
      }
    }
  }

  /// Links stand on a page, on a cell and in the bubble of a message, which is a control or a mark of one's own on a page.
  /// Elsewhere the words on those two are black or white. iOS writes on the main button of a bar in black on a dark screen.
  @Test(arguments: Accent.allCases) func everyAccentCanBeReadAndWrittenOn(_ accent: Accent) {
    for isDark in [false, true] {
      let pages: [UInt32] = isDark ? [0x000000, 0x1C1C1E, 0x2C2C2E] : [0xFFFFFF, 0xF2F2F7]
      let bubbles = pages.prefix(isDark ? 2 : 1).flatMap { page in
        let page = Contrast.parts(page)
        return [Grounds.control(on: page, isDark: isDark), Grounds.own(accent, on: page, isDark: isDark)]
      }
      for isStrong in [false, true] {
        let words = Contrast.parts(accent.words.value(isDark: isDark, isStrong: isStrong))
        for ground in pages.map(Contrast.parts) + bubbles {
          #expect(Contrast.between(words, ground) >= 4.5, "on \(ground), dark: \(isDark), strong: \(isStrong)")
        }
      }
    }
    let fill = Contrast.parts(accent.fill.value(isDark: true, isStrong: false))
    #expect(Contrast.between(Contrast.parts(0x000000), fill) >= 4.5)
  }

  @Test func smallSquareAvatarsAreNoRounderThanRoundedOnes() {
    for side in [16.0, 24, 30, 40, 72, 104] {
      let corners = [AvatarForm.round, .rounded, .square].map { $0.corner(of: side) }
      #expect(corners[0] == side / 2 && corners[1] < corners[0] && corners[2] < corners[1], "\(side)")
    }
  }
}

/// What words stand on: the system's pages and cells, alone, under a control and under a mark of one's own.
private enum Grounds {
  static func all(isDark: Bool) -> [(String, [Double])] {
    // On a dark screen a sheet's page and cells are lighter than those of the page under it.
    let pages: [(String, UInt32)] =
      isDark
      ? [("page", 0x000000), ("cell or sheet", 0x1C1C1E), ("cell of a sheet", 0x2C2C2E)]
      : [("page", 0xFFFFFF), ("grouped page", 0xF2F2F7)]
    return pages.flatMap { name, page in
      let page = Contrast.parts(page)
      return [(name, page), ("control on \(name)", control(on: page, isDark: isDark))]
        + Accent.allCases.map { ("\($0) mark on \(name)", own($0, on: page, isDark: isDark)) }
    }
  }

  static func control(on page: [Double], isDark: Bool) -> [Double] {
    Contrast.laid(Contrast.parts(0x767680), isDark ? 0.24 : 0.12, on: page)
  }

  static func own(_ accent: Accent, on page: [Double], isDark: Bool) -> [Double] {
    Contrast.laid(Contrast.parts(accent.words.value(isDark: isDark, isStrong: false)), 0.15, on: page)
  }
}

private enum Contrast {
  static func parts(_ value: UInt32) -> [Double] { [16, 8, 0].map { Double(value >> $0 & 0xFF) / 255 } }

  static func laid(_ top: [Double], _ share: Double, on ground: [Double]) -> [Double] {
    zip(top, ground).map { $0 * share + $1 * (1 - share) }
  }

  /// As WCAG 2 has it.
  static func between(_ one: [Double], _ other: [Double]) -> Double {
    let lights = [light(one), light(other)].sorted()
    return (lights[1] + 0.05) / (lights[0] + 0.05)
  }

  private static func light(_ parts: [Double]) -> Double {
    let linear = parts.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }
}
