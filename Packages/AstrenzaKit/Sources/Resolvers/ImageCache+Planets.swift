import CoreGraphics
import Foundation
import HTTPFetch
import NostrKit
import ResolverCore
import Stellarid

/// The planets of people without a picture (`Stellarid`), drawn from their public key and kept in memory among the
/// pictures. Not on the disk: one is drawn again in two thousandths of a second.
extension ImageCache {
  /// The planet, if it is drawn already.
  public func planet(of person: PublicKey) -> DecodedImage? { image(Self.planetName(person), .avatar) }

  /// Draws the planet off the main actor, one after another, unless it is drawn already.
  public func drawPlanet(of person: PublicKey) async -> DecodedImage? {
    await PlanetPainter.shared.draw(person, in: self)
  }

  fileprivate static func planetName(_ person: PublicKey) -> String { "stellarid:\(person.hex)" }
}

private actor PlanetPainter {
  static let shared = PlanetPainter()

  func draw(_ person: PublicKey, in cache: ImageCache) -> DecodedImage? {
    if let drawn = cache.planet(of: person) { return drawn }
    guard let image = Self.image(of: Stellarid.avatar(of: person.hex)) else { return nil }
    let planet = DecodedImage(cgImage: image)
    cache.keep(planet, for: ImageCache.planetName(person), .avatar)
    return planet
  }

  /// Three times as large, each pixel a square: scaled to a circle's size from there, the pixels stay even.
  private static func image(of picture: PlanetPicture) -> CGImage? {
    let side = picture.side
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: Data(picture.pixels) as CFData),
      let small = CGImage(
        width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent),
      let context = CGContext(
        data: nil, width: side * 3, height: side * 3, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.interpolationQuality = .none
    context.draw(small, in: CGRect(x: 0, y: 0, width: side * 3, height: side * 3))
    return context.makeImage()
  }
}
