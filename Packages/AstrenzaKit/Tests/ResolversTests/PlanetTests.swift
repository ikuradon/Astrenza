import CoreGraphics
import Foundation
import NostrKit
import NostrTestSupport
import ResolverCore
import Stellarid
import Testing

@testable import Resolvers

/// Somebody without a picture: what is drawn for them is there once it is drawn, the same pixels, and is not drawn
/// twice.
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

  /// The landscape of a banner too, and it is larger full screen: every pixel of it a larger square, in the same shape.
  @Test func aLandscapeIsDrawnOnceAndEnlargedForTheFullScreen() async throws {
    let cache = ImageCache(pixelSizes: [:], directory: nil) { _, _ -> Data? in nil }
    let person = TestSigner(label: "landscape").publicKey
    #expect(cache.landscape(of: person) == nil)
    let drawn = try #require(await cache.drawLandscape(of: person))
    #expect(cache.landscape(of: person)?.cgImage === drawn.cgImage)
    #expect(await cache.drawLandscape(of: person)?.cgImage === drawn.cgImage)
    #expect(cache.planet(of: person) == nil)

    let large = try #require(await cache.drawLargeLandscape(of: person))
    #expect(large.sourceWidth == drawn.sourceWidth && large.sourceHeight == drawn.sourceHeight)
    let landscape = StellaridBanner.landscape(of: person.hex)
    for (image, square) in [(drawn.cgImage, 3), (large.cgImage, 6)] {
      #expect(image.width == landscape.width * square && image.height == landscape.height * square)
      let bytes = try #require(image.dataProvider?.data as Data?)
      for (x, y) in [(0, 0), (240, 120), (landscape.width - 1, landscape.height - 1)] {
        let from = (y * square + 1) * image.bytesPerRow + (x * square + 1) * 4
        let pixel = (y * landscape.width + x) * 4
        #expect(Array(bytes[from..<(from + 3)]) == Array(landscape.pixels[pixel..<(pixel + 3)]))
      }
    }
  }

  /// A profile names any string as its picture: none of them is what was drawn for somebody.
  @Test func noPictureStringReachesADrawnPicture() async throws {
    let cache = ImageCache(pixelSizes: [:], directory: nil) { _, _ -> Data? in nil }
    let person = TestSigner(label: "planet").publicKey
    _ = try #require(await cache.drawPlanet(of: person))
    _ = try #require(await cache.drawLandscape(of: person))
    for picture in ["stellarid:\(person.hex)", person.hex] {
      for use in [ImageUse.avatar, .media] {
        #expect(cache.image(picture, use) == nil)
        #expect(await cache.loadOutcome(picture, use) == .refused)
      }
    }
  }
}
