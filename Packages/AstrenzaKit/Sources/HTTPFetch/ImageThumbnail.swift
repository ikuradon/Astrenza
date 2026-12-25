import CoreGraphics
import Foundation
import ImageIO

/// A decoded image, immutable. `CGImage` is immutable and safe to share across threads.
public struct DecodedImage: Hashable, @unchecked Sendable {
  public let cgImage: CGImage
  /// The size of the picture it was decoded from, in pixels, with its orientation applied: the same for every
  /// thumbnail of the same bytes, whatever size the thumbnail has.
  public let sourceWidth: Int
  public let sourceHeight: Int
  /// It was decoded from a copy that was compressed again: the original shows more, however small it is.
  public let isFromCopy: Bool
  /// What the server that sent the copy says it looks like, blurred (a blurhash, as it was written).
  public let blurhash: String?

  /// A picture made on the device is its own source.
  public init(cgImage: CGImage) {
    self.init(cgImage: cgImage, sourceWidth: cgImage.width, sourceHeight: cgImage.height)
  }

  public init(
    cgImage: CGImage, sourceWidth: Int, sourceHeight: Int, isFromCopy: Bool = false, blurhash: String? = nil
  ) {
    self.isFromCopy = isFromCopy
    self.blurhash = blurhash
    self.cgImage = cgImage
    self.sourceWidth = sourceWidth
    self.sourceHeight = sourceHeight
  }

  public var pixelWidth: Int { cgImage.width }
  public var pixelHeight: Int { cgImage.height }
  /// It has every pixel of its source: no other decode of it is sharper.
  public var isWhole: Bool { !isFromCopy && pixelWidth >= sourceWidth && pixelHeight >= sourceHeight }
}

/// Why an image did not load.
public enum ImageLoadError: Error, Hashable, Sendable {
  case load(HTTPSLoadError)
  /// Not an image ImageIO decodes, or one larger than `ImageThumbnail.maximumPixels`.
  case undecodable
}

/// Decodes untrusted image bytes into a thumbnail sized for the box that shows it, never the full image: a small file
/// can declare a huge image, so the declared size is checked before anything is decoded.
public enum ImageThumbnail {
  /// Images that declare more pixels than this are refused unread (a 64-megapixel image is 256 MB decoded).
  public static let maximumPixels = 64 * 1024 * 1024
  /// The longer side of a thumbnail that fills a box is at most this many times the box's side.
  public static let maximumFillAspect = 4

  /// A thumbnail whose longer side is at most `maximumPixelSize`, with the image's orientation applied: it fits a box
  /// of that side. Nil when the image declares more than `maximumPixels` pixels.
  public static func decode(
    _ data: Data, maximumPixelSize: Int, maximumPixels: Int = ImageThumbnail.maximumPixels
  ) -> DecodedImage? {
    guard maximumPixelSize > 0, let image = open(data, maximumPixels: maximumPixels) else { return nil }
    return thumbnail(image, longerSide: maximumPixelSize)
  }

  /// A thumbnail whose shorter side covers a square box of `side` pixels, so a box drawn with `scaledToFill` shows it
  /// without scaling it up, with the image's orientation applied. Its longer side is at most `maximumFillAspect` times
  /// `side` (an image more elongated than that is decoded narrower and scaled up a little, rather than decoded wide),
  /// and never more than the image's. Nil when the image declares more than `maximumPixels` pixels.
  ///
  /// Fitting the longer side into the box instead (`decode(_:maximumPixelSize:)`) leaves the shorter side short of the
  /// box, and filling then scales it up: a 2:1 image in a square box is drawn at twice its decoded size, blurred.
  public static func decode(
    _ data: Data, filling side: Int, maximumPixels: Int = ImageThumbnail.maximumPixels
  ) -> DecodedImage? {
    guard side > 0, let image = open(data, maximumPixels: maximumPixels) else { return nil }
    return thumbnail(image, longerSide: longerSide(filling: side, width: image.width, height: image.height))
  }

  /// The longer side of the thumbnail that `decode(_:filling:)` makes of an image of this size; no side may be zero.
  public static func longerSide(filling side: Int, width: Int, height: Int) -> Int {
    let (longer, shorter) = (max(width, height), min(width, height))
    let (scaled, overflow) = side.multipliedReportingOverflow(by: longer)
    let covering = overflow ? Int.max : (scaled + shorter - 1) / shorter
    let (bound, boundOverflow) = side.multipliedReportingOverflow(by: maximumFillAspect)
    return min(covering, boundOverflow ? Int.max : bound, longer)
  }

  /// An image source and its declared size in pixels, as stored.
  private struct Source {
    let source: CGImageSource
    let width: Int
    let height: Int
    /// Its EXIF orientation turns it a quarter (orientations 5 to 8): it shows `height` wide.
    let turned: Bool
  }

  /// Nil when `data` is no image or declares more than `maximumPixels` pixels.
  private static func open(_ data: Data, maximumPixels: Int) -> Source? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, options),
      CGImageSourceGetCount(source) > 0,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= maximumPixels / height
    else { return nil }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    return Source(source: source, width: width, height: height, turned: (5...8).contains(orientation))
  }

  private static func thumbnail(_ image: Source, longerSide: Int) -> DecodedImage? {
    let thumbnailOptions =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: longerSide,
      ] as CFDictionary
    guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(image.source, 0, thumbnailOptions) else { return nil }
    return DecodedImage(
      cgImage: thumbnail, sourceWidth: image.turned ? image.height : image.width,
      sourceHeight: image.turned ? image.width : image.height)
  }
}

/// Loads images through a `PublicHTTPSLoader` and decodes them as thumbnails. The image cache (memory and disk) is
/// built over this; it adds no cache of its own.
public struct PublicImageLoader: Sendable {
  /// Image bodies larger than this are refused while they stream.
  public static let maximumSize = 8 * 1024 * 1024

  public let loader: PublicHTTPSLoader

  public init(loader: PublicHTTPSLoader) {
    self.loader = loader
  }

  /// The image at `url`, decoded to fill a square box of `side` pixels (`ImageThumbnail.decode(_:filling:)`).
  public func image(at url: URL, filling side: Int) async throws(ImageLoadError) -> DecodedImage {
    let resource: HTTPSResource
    do {
      resource = try await loader.load(
        url, accept: "image/*", maximumSize: Self.maximumSize, redirects: PublicHTTPSLoader.pictureRedirects)
    } catch {
      throw .load(error)
    }
    guard let image = ImageThumbnail.decode(resource.body, filling: side) else {
      throw .undecodable
    }
    return image
  }
}
