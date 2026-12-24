import Testing

@testable import ResolverCore

/// What a box draws until its picture is there (docs/spec.md, "A post in a list"). The colours were worked out from the
/// public description of the algorithm by other code than the app's.
struct BlurhashTests {
  private static func colour(_ pixels: [UInt8], _ x: Int, _ y: Int, width: Int) -> [Int] {
    pixels[(y * width + x) * 4..<(y * width + x) * 4 + 4].map(Int.init)
  }

  private static func isNear(_ one: [Int], _ other: [Int], within limit: Int) -> Bool {
    zip(one, other).allSatisfy { abs($0 - $1) <= limit }
  }

  @Test func aKnownHashShowsItsColours() throws {
    let blurred = try #require(Blurhash("LEHV6nWB2yk8pyo0adR*.7kCMdnj")).pixels(width: 32, height: 32)
    #expect(blurred.count == 32 * 32 * 4)
    for (x, y, colour) in [
      (0, 0, [135, 164, 177, 255]), (31, 0, [137, 165, 181, 255]), (0, 31, [136, 144, 147, 255]),
      (31, 31, [132, 142, 147, 255]), (16, 16, [158, 125, 106, 255]),
    ] {
      let drawn = Self.colour(blurred, x, y, width: 32)
      #expect(Self.isNear(drawn, colour, within: 1), "\(x), \(y): \(drawn)")
    }
    // A single wave is one colour.
    let plain = try #require(Blurhash("003v,.")).pixels(width: 2, height: 1)
    #expect(plain == [32, 64, 128, 255, 32, 64, 128, 255])
  }

  /// An event can say anything.
  @Test(arguments: [
    "", "0", "00000", "LEHV6nWB2yk8pyo0adR*.7kCMdn", "LEHV6nWB2yk8pyo0adR*.7kCMdnjj", "LEHV6nWB2yk8pyo0adR*.7kCMd j",
    "LEHV6nWB2yk8pyo0adR*.7kCMdñ", "}00000", "~" + String(repeating: "0", count: 165),
    String(repeating: "|", count: 5_000),
  ])
  func aBrokenHashIsNone(_ text: String) {
    #expect(Blurhash(text) == nil)
  }

  /// The most waves, all of them as far off as the digits go, still draw.
  @Test func theLongestHashDraws() throws {
    let blurhash = try #require(Blurhash("|" + String(repeating: "~", count: 165)))
    #expect(blurhash.pixels(width: 3, height: 2).count == 24 && blurhash.pixels(width: 0, height: 2).isEmpty)
  }

  /// A picture that is red at the left and blue at the right.
  @Test func aPicturesHashShowsThePicture() throws {
    for (width, height, waves) in [(32, 18, "L"), (18, 32, "T")] {
      let pixels = (0..<width * height).flatMap { ($0 % width) * 2 < width ? [220, 20, 20, 255] : [20, 20, 220, 255] }
      let blurhash = try #require(Blurhash(pixels: pixels.map(UInt8.init), width: width, height: height))
      #expect(blurhash.text.count == 28 && blurhash.text.hasPrefix(waves))
      #expect(Blurhash(blurhash.text) == blurhash)
      let drawn = blurhash.pixels(width: 4, height: 4)
      for y in 0..<4 {
        let (left, right) = (Self.colour(drawn, 0, y, width: 4), Self.colour(drawn, 3, y, width: 4))
        #expect(left[0] > 180 && left[2] < 90 && right[2] > 180 && right[0] < 90, "\(left), \(right)")
      }
    }
    #expect(Blurhash(pixels: [1, 2, 3], width: 1, height: 1) == nil)
  }
}
