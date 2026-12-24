import CoreGraphics
import Foundation
import HTTPFetch
import ResolverCore

/// The blurred pictures of the media boxes, tiny ones drawn scaled up: a grid's "+N" tile from its thumbnail, and a box
/// whose picture is not there from its blurhash. Each is made once, so no blur filter and no decoding runs while the
/// list scrolls. A blurhash is decoded where it is drawn, in some 0.04 ms: decoded elsewhere, the box would be grey
/// first.
@MainActor
final class HomeMediaBlur {
  static let shared = HomeMediaBlur()

  /// The longer side of a thumbnail's downsample, in pixels.
  static let side = 12
  /// Both sides of a decoded blurhash, whatever the shape of its picture: it is stretched to it.
  static let placeholderSide = 32
  private var downsamples = Made<String>()
  private var placeholders = Made<Blurhash>()

  func tiny(_ url: String, _ picture: DecodedImage) -> CGImage? {
    downsamples.image(of: url) { Self.downsample(picture.cgImage) }
  }

  func placeholder(_ blurhash: Blurhash) -> CGImage? {
    placeholders.image(of: blurhash) { Self.decode(blurhash) }
  }

  /// Images by what they are made from.
  private struct Made<Key: Hashable> {
    /// How many are kept, the oldest made out first past it (4 KB each at most).
    private static var capacity: Int { 200 }
    private var made: [Key: CGImage] = [:]
    private var order: [Key] = []

    mutating func image(of key: Key, make: () -> CGImage?) -> CGImage? {
      if let known = made[key] { return known }
      guard let image = make() else { return nil }
      made[key] = image
      order.append(key)
      if order.count > Self.capacity { made[order.removeFirst()] = nil }
      return image
    }
  }

  static func decode(_ blurhash: Blurhash) -> CGImage? {
    let pixels = blurhash.pixels(width: placeholderSide, height: placeholderSide)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(pixels) as CFData)
    else { return nil }
    return CGImage(
      width: placeholderSide, height: placeholderSide, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: placeholderSide * 4, space: space,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil,
      shouldInterpolate: true, intent: .defaultIntent)
  }

  static func downsample(_ image: CGImage) -> CGImage? {
    guard image.width > 0, image.height > 0 else { return nil }
    let scale = CGFloat(side) / CGFloat(max(image.width, image.height))
    let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
    let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}
