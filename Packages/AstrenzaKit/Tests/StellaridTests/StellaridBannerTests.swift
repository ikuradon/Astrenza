import Crypto
import Foundation
import Stellarid
import Testing

/// The landscape drawn for a synthetic public key, one for each kind of ground: the same pixels on every system, today
/// and after every change, or somebody's banner would be another one.
struct StellaridBannerTests {
  /// The byte a key repeats, and the first half of the SHA-256 of its landscape's pixels.
  static let landscapes: [(byte: String, pixels: String)] = [
    // Mesas, on a planet of domain warping.
    ("01", "171468e3307879555d5b2c2f3ce00c6c"),
    // Clouds, on one of horizontal stripes.
    ("02", "d7b368a45ae6a621a4f07461070c0dd9"),
    // Peaks, on a ridged one.
    ("03", "c076dcde350fb0338ee29810f19902f2"),
    // Dunes under a ring, on one of gradation.
    ("04", "6e4d18d3313bf7ee2048864c931e59a1"),
    // Hills, on one of simplex noise.
    ("05", "82addc1e8766aea98906faa7cc2c5b03"),
    // The sea, on one like the earth.
    ("06", "7e274f80599dbf2822a21aa73fc8b43b"),
    // Columns, on one of vertical stripes.
    ("0a", "f45896a45dfaf5ecc7dc446c7e7d1916"),
    // The shell of a hollow one.
    ("9b", "8490dfb78cb573fe39b6c36c3cc068ed"),
  ]

  private func landscape(_ byte: String) -> BannerPicture {
    StellaridBanner.landscape(of: String(repeating: byte, count: 32))
  }

  @Test(arguments: landscapes) func aKeyHasOneLandscapeEverywhere(_ expected: (byte: String, pixels: String)) {
    let picture = landscape(expected.byte)
    #expect(picture.width == 360 && picture.height == 216)
    #expect(picture.pixels.count == picture.width * picture.height * 4)
    let sum = SHA256.hash(data: Data(picture.pixels)).prefix(16).map { String(format: "%02x", $0) }.joined()
    #expect(sum == expected.pixels)
    #expect(landscape(expected.byte) == picture)
  }

  @Test func twoKeysHaveTwoLandscapes() {
    #expect(landscape("07") != landscape("08"))
  }
}
