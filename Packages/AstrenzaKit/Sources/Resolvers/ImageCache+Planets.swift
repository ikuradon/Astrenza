import CoreGraphics
import Foundation
import HTTPFetch
import NostrKit
import Stellarid

/// What stands for the pictures somebody does not have, drawn from their public key and kept in memory among the
/// pictures: a planet for the avatar (`Stellarid`), a landscape on it for the banner (`StellaridBanner`). Not on the
/// disk: a planet is drawn again in two thousandths of a second, a landscape in some ten.
extension ImageCache {
  /// The planet, if it is drawn already.
  public func planet(of person: PublicKey) -> DecodedImage? { image(.planet(person)) }

  /// Draws the planet off the main actor, one after another, unless it is drawn already.
  public func drawPlanet(of person: PublicKey) async -> DecodedImage? {
    await Painter.planets.draw(.planet(person), in: self) {
      let picture = Stellarid.avatar(of: person.hex)
      return Self.image(of: picture.pixels, width: picture.side, height: picture.side)
    }
  }

  /// The landscape, if it is drawn already.
  public func landscape(of person: PublicKey) -> DecodedImage? { image(.landscape(person)) }

  /// As `drawPlanet(of:)`, for the landscape. No planet of a list waits for it.
  public func drawLandscape(of person: PublicKey) async -> DecodedImage? {
    await Painter.landscapes.draw(.landscape(person), in: self) {
      let picture = StellaridBanner.landscape(of: person.hex)
      return Self.image(of: picture.pixels, width: picture.width, height: picture.height)
    }
  }

  /// The landscape for the full screen, twice as large as in the profile. Whoever shows it holds it.
  public func drawLargeLandscape(of person: PublicKey) async -> DecodedImage? {
    guard let drawn = await drawLandscape(of: person), let large = Self.enlarged(drawn.cgImage, times: 2)
    else { return nil }
    return DecodedImage(cgImage: large, sourceWidth: drawn.sourceWidth, sourceHeight: drawn.sourceHeight)
  }

  /// Three times as large, each pixel a square: scaled to its size on the screen from there, the pixels stay even.
  private static func image(of pixels: [UInt8], width: Int, height: Int) -> DecodedImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: Data(pixels) as CFData),
      let small = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)
    else { return nil }
    return enlarged(small, times: 3).map { DecodedImage(cgImage: $0) }
  }

  private static func enlarged(_ image: CGImage, times: Int) -> CGImage? {
    let (width, height) = (image.width * times, image.height * times)
    guard let space = image.colorSpace,
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}

private actor Painter {
  static let planets = Painter()
  static let landscapes = Painter()

  func draw(
    _ key: ImageCache.Key, in cache: ImageCache, _ picture: @Sendable () -> DecodedImage?
  ) -> DecodedImage? {
    if let drawn = cache.image(key) { return drawn }
    guard let image = picture() else { return nil }
    cache.keep(image, key)
    return image
  }
}
