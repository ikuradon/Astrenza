import Crypto
import Foundation
import Testing

@testable import Stellarid

/// The port draws stellarid's own pictures: the pixels stellarid makes of synthetic public keys, one for each of its
/// colour schemes and surfaces, made once with its own code.
struct StellaridTests {
  /// The byte a key repeats, and the first half of the SHA-256 of its picture's pixels.
  static let pictures: [(byte: String, pixels: String)] = [
    // Analogous, domain warping.
    ("01", "0200eb140b9d3b99572bb883a2156e5a"),
    // Complementary, horizontal stripes.
    ("02", "99439bde56f44af7380d3ea79155d62d"),
    // Complementary, ridged.
    ("03", "e02a8a5fd00364ac8a358ec8a35a147b"),
    // Complementary, gradation.
    ("04", "3dc1de73c01e9b0009f63d0313db7730"),
    // Split complementary, simplex.
    ("05", "1541e99500c2911cc6efb1c535efe694"),
    // Earth, domain warping.
    ("06", "80c0e0d5965207032b675d762cc3c7c1"),
    // Complementary, vertical stripes.
    ("0a", "44c2bf314947f5f61ff0009e05c7660c"),
    // Triad, simplex.
    ("0d", "85a057f000cd14cf267801c50433beb7"),
    // Cavity, domain warping.
    ("9b", "ceb191bc2bcf78e35ff18354645638c5"),
  ]

  private func key(_ byte: String) -> String { String(repeating: byte, count: 32) }

  @Test(arguments: pictures) func aPictureIsStellaridsOwn(_ expected: (byte: String, pixels: String)) {
    let picture = Stellarid.picture(of: key(expected.byte))
    #expect(picture.side == 144)
    let sum = SHA256.hash(data: Data(picture.pixels)).prefix(16).map { String(format: "%02x", $0) }.joined()
    #expect(sum == expected.pixels)
  }

  /// The avatar is the middle of that picture, cut to the planet: each of its rows is a run of one there.
  @Test(arguments: pictures) func anAvatarIsTheMiddleOfThePicture(_ expected: (byte: String, pixels: String)) {
    let picture = Stellarid.picture(of: key(expected.byte))
    let avatar = Stellarid.avatar(of: key(expected.byte))
    #expect((44...82).contains(avatar.side))
    let margin = (picture.side - avatar.side) / 2
    for row in 0..<avatar.side {
      let from = ((row + margin) * picture.side + margin) * 4
      let line = picture.pixels[from..<(from + avatar.side * 4)]
      #expect(avatar.pixels[(row * avatar.side * 4)..<((row + 1) * avatar.side * 4)].elementsEqual(line))
    }
  }

  /// The first face of the turning planet is the planet of the picture, without what goes round it.
  @Test(arguments: pictures) func aTurnBeginsWithThePictureOfThePlanet(_ expected: (byte: String, pixels: String)) {
    let scene = Scene(key(expected.byte))
    var canvas = Canvas(scene.palette.background)
    for planet in scene.planets.reversed() { planet.drawBack(on: &canvas) }
    for planet in scene.planets { planet.drawFront(on: &canvas) }
    let picture = canvas.square(of: PlanetTurn.side)
    let turn = Stellarid.turn(of: key(expected.byte), faces: 4)
    #expect(turn.avatar == Stellarid.avatar(of: key(expected.byte)).side)
    #expect(turn.sky == Array(picture.pixels.prefix(3)))
    #expect(turn.pixels.count == picture.pixels.count * 4)
    // Around the rim it is clear, where the picture has its sky.
    let places = stride(from: 0, to: picture.pixels.count, by: 4)
    #expect(
      places.allSatisfy { turn.pixels[$0 + 3] == 0 || turn.pixels[$0..<($0 + 4)] == picture.pixels[$0..<($0 + 4)] })
    #expect(places.count { turn.pixels[$0 + 3] == 255 } > scene.size * scene.size * 3 / 4)
    let far = turn.pixels[(picture.pixels.count * 2)..<(picture.pixels.count * 3)]
    #expect(!far.elementsEqual(picture.pixels), "the far side is the near one")
  }
}
