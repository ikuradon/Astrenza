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
    for (name, shade) in Meaning.allCases.map({ ("\($0)", $0.fill) }) + [("main button", .accentFill)] {
      for (isDark, isStrong) in [(false, false), (false, true), (true, false), (true, true)] {
        let fill = Contrast.parts(shade.value(isDark: isDark, isStrong: isStrong))
        #expect(Contrast.between(Contrast.parts(0xFFFFFF), fill) >= 4.5, "\(name)")
      }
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
    let control = (colour: Contrast.parts(0x767680), share: isDark ? 0.24 : 0.12)
    let own = (colour: Contrast.parts(isDark ? 0xA39DFF : 0x5048D6), share: 0.15)
    return pages.flatMap { name, page in
      let page = Contrast.parts(page)
      return [
        (name, page), ("control on \(name)", Contrast.laid(control.colour, control.share, on: page)),
        ("own mark on \(name)", Contrast.laid(own.colour, own.share, on: page)),
      ]
    }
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
