import CoreGraphics
import Foundation
import ImageIO

/// A decoded image, immutable. `CGImage` is immutable and safe to share across threads.
public struct DecodedImage: @unchecked Sendable {
  public let cgImage: CGImage

  public var pixelWidth: Int { cgImage.width }
  public var pixelHeight: Int { cgImage.height }
}

/// Why an image did not load.
public enum ImageLoadError: Error, Hashable, Sendable {
  case load(HTTPSLoadError)
  /// Not an image ImageIO decodes, or one larger than `ImageThumbnail.maximumPixels`.
  case undecodable
}

/// Decodes untrusted image bytes into a thumbnail no larger than the box that shows it, never the full image: a small
/// file can declare a huge image, so the declared size is checked before anything is decoded.
public enum ImageThumbnail {
  /// Images that declare more pixels than this are refused unread (a 64-megapixel image is 256 MB decoded).
  public static let maximumPixels = 64 * 1024 * 1024

  /// A thumbnail whose longer side is at most `maximumPixelSize`, with the image's orientation applied; nil when the
  /// image declares more than `maximumPixels` pixels.
  public static func decode(
    _ data: Data, maximumPixelSize: Int, maximumPixels: Int = ImageThumbnail.maximumPixels
  ) -> DecodedImage? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard maximumPixelSize > 0, let source = CGImageSourceCreateWithData(data as CFData, options),
      CGImageSourceGetCount(source) > 0,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= maximumPixels / height
    else { return nil }
    let thumbnailOptions =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
      ] as CFDictionary
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
    return DecodedImage(cgImage: image)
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

  /// The image at `url`, decoded to at most `maximumPixelSize` on its longer side.
  public func image(at url: URL, maximumPixelSize: Int) async throws(ImageLoadError) -> DecodedImage {
    let resource: HTTPSResource
    do {
      resource = try await loader.load(url, accept: "image/*", maximumSize: Self.maximumSize)
    } catch {
      throw .load(error)
    }
    guard let image = ImageThumbnail.decode(resource.body, maximumPixelSize: maximumPixelSize) else {
      throw .undecodable
    }
    return image
  }
}
