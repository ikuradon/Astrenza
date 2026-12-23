import CoreGraphics
import Foundation
import NostrKit
import NostrTestSupport
import Stellarid
import Testing

@testable import Resolvers

/// Somebody without a picture: the planet is there once it is drawn, the same pixels, and is not drawn twice.
@Suite(.hangCap)
struct PlanetTests {
  @Test func aPlanetIsDrawnOnceAndKept() async throws {
    let cache = ImageCache(pixelSizes: [:], directory: nil) { _, _ -> Data? in nil }
    let person = TestSigner(label: "planet").publicKey
    #expect(cache.planet(of: person) == nil)
    let drawn = try #require(await cache.drawPlanet(of: person)).cgImage
    #expect(cache.planet(of: person)?.cgImage === drawn)
    #expect(await cache.drawPlanet(of: person)?.cgImage === drawn)

    let avatar = Stellarid.avatar(of: person.hex)
    #expect(drawn.width == avatar.side * 3)
    let bytes = try #require(drawn.dataProvider?.data as Data?)
    for (x, y) in [(0, 0), (avatar.side / 2, avatar.side / 2), (avatar.side - 1, avatar.side / 3)] {
      let from = (y * 3 + 1) * drawn.bytesPerRow + (x * 3 + 1) * 4
      let pixel = (y * avatar.side + x) * 4
      #expect(Array(bytes[from..<(from + 3)]) == Array(avatar.pixels[pixel..<(pixel + 3)]))
    }
  }

  /// A profile names any string as its picture: none of them is somebody's planet.
  @Test func noPictureStringReachesAPlanet() async throws {
    let cache = ImageCache(pixelSizes: [:], directory: nil) { _, _ -> Data? in nil }
    let person = TestSigner(label: "planet").publicKey
    _ = try #require(await cache.drawPlanet(of: person))
    for picture in ["stellarid:\(person.hex)", person.hex] {
      #expect(cache.image(picture, .avatar) == nil)
      #expect(await cache.loadOutcome(picture, .avatar) == .refused)
    }
  }
}
