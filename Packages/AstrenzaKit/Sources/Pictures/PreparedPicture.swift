import CoreGraphics
import CryptoKit
import Foundation
import HTTPFetch
import ImageIO
import ResolverCore
import UniformTypeIdentifiers

/// Why a picture cannot be added to a post.
public enum PictureProblem: Error, Hashable, Sendable {
  /// Not a picture ImageIO decodes.
  case unreadable
  /// It has more pixels than are safe to decode, or does not get small enough for a post.
  case tooLarge
}

/// A picture as it is posted (docs/spec.md, "Pictures in a post"): drawn again from the picked file, so that nothing but
/// its pixels is left. Where and when it was taken, the camera and everything else a file can carry stay behind, known
/// or unknown. It stands upright, in sRGB, and is a JPEG, or a PNG when one can see through it. Of a moving picture it
/// is the first one.
public struct PreparedPicture: Sendable {
  /// The longest side at most, in pixels.
  public static let longestSide = 2048
  /// Below what the app itself loads of a picture (`PublicImageLoader.maximumSize`).
  public static let maximumFileSize = 5 << 20
  private static let quality = 0.85

  /// What the post does not show of the picked picture, and the composer says beside it.
  public enum Loss: String, Codable, Sendable {
    /// It moved, and this is the first of its pictures.
    case movement
  }

  public let file: Data
  public let mediaType: String
  public let width: Int
  public let height: Int
  /// The picture blurred, in a few characters (NIP-92 `blurhash`): what others see of it until it has loaded.
  public let blurhash: String?
  /// Of `file`, in lowercase hex.
  public let sha256: String
  public let lost: Loss?

  /// Of a file that is here for this alone, as the system's picker hands one over. It is deleted before it is drawn: that
  /// takes a while, and an app that is killed meanwhile would leave the original, with its place and date, on the disk.
  public init(consuming file: URL) throws(PictureProblem) {
    // Mapped, so it stays readable until it is drawn.
    let original = try? Data(contentsOf: file, options: .alwaysMapped)
    try? FileManager.default.removeItem(at: file)
    guard let original else { throw .unreadable }
    try self.init(redrawing: original)
  }

  /// Draws `original`, the content of a picture's file, at its new size: the full picture is never held. Slow, so not for
  /// the main actor, and for one picture after the other.
  public init(
    redrawing original: Data, maximumPixels: Int = ImageThumbnail.maximumPixels, maximumFileSize: Int = maximumFileSize
  ) throws(PictureProblem) {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(original as CFData, options), CGImageSourceGetCount(source) > 0,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil)
        as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
    else { throw .unreadable }
    guard width <= maximumPixels / height else { throw .tooLarge }
    lost = Self.isMoving(source) ? .movement : nil
    var side = min(Self.longestSide, max(width, height))
    // A smaller one, for the rare picture whose file is still too big: a large one that is partly transparent.
    while true {
      guard let drawn = autoreleasepool(invoking: { Self.draw(source, longestSide: side) }) else { throw .unreadable }
      if drawn.file.count <= maximumFileSize {
        (file, mediaType) = (drawn.file, drawn.mediaType)
        (self.width, self.height, blurhash) = (drawn.width, drawn.height, drawn.blurhash)
        sha256 = SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined()
        return
      }
      side = side * 3 / 4
      guard side >= 256 else { throw .tooLarge }
    }
  }

  /// Other files with more than one picture, such as an icon in several sizes, do not move.
  private static func isMoving(_ source: CGImageSource) -> Bool {
    guard CGImageSourceGetCount(source) > 1, let type = CGImageSourceGetType(source) else { return false }
    return [UTType.gif, .png, .webP].map(\.identifier).contains(type as String)
  }

  private struct Drawn {
    let file: Data
    let mediaType: String
    let width: Int
    let height: Int
    let blurhash: String?
  }

  private static func draw(_ source: CGImageSource, longestSide: Int) -> Drawn? {
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: longestSide,
      ] as CFDictionary
    let index = CGImageSourceGetPrimaryImageIndex(source)
    guard let small = CGImageSourceCreateThumbnailAtIndex(source, index, options) else { return nil }
    let mayBeTransparent = ![.none, .noneSkipFirst, .noneSkipLast].contains(small.alphaInfo)
    let alpha = mayBeTransparent ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: small.width, height: small.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: alpha.rawValue)
    else { return nil }
    context.draw(small, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
    let type = mayBeTransparent && isTransparent(context) ? UTType.png : .jpeg
    guard let image = context.makeImage(), let file = encode(image, as: type), let name = type.preferredMIMEType
    else { return nil }
    return Drawn(
      file: file, mediaType: name, width: small.width, height: small.height, blurhash: blurhash(of: image, in: space))
  }

  /// Made of the picture scaled down: a blurhash keeps nothing smaller than a quarter of it. Where one can see through
  /// the picture it is white.
  private static func blurhash(of image: CGImage, in space: CGColorSpace) -> String? {
    let scale = 32 / Double(max(image.width, image.height))
    let width = max(1, Int((Double(image.width) * scale).rounded()))
    let height = max(1, Int((Double(image.height) * scale).rounded()))
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    let frame = CGRect(x: 0, y: 0, width: width, height: height)
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(frame)
    context.interpolationQuality = .high
    context.draw(image, in: frame)
    guard let data = context.data else { return nil }
    let pixels = [UInt8](UnsafeRawBufferPointer(start: data, count: width * height * 4))
    return Blurhash(pixels: pixels, width: width, height: height)?.text
  }

  /// Most pictures that could be transparent, such as screenshots, are not.
  private static func isTransparent(_ context: CGContext) -> Bool {
    guard let data = context.data else { return false }
    let bytes = UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * context.height)
    for row in 0..<context.height {
      let start = row * context.bytesPerRow
      for alpha in stride(from: start + 3, to: start + context.width * 4, by: 4) where bytes[alpha] < 255 {
        return true
      }
    }
    return false
  }

  private static func encode(_ image: CGImage, as type: UTType) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
      return nil
    }
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }
}
