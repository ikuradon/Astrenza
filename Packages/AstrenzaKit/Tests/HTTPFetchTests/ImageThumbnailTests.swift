import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import HTTPFetch

/// Image decoding from synthetic images made here (no network).
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ImageThumbnailTests {
  /// A PNG of `width` x `height` pixels, filled with one colour.
  static func png(width: Int, height: Int) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
  }

  @Test func anImageIsDecodedToAThumbnailNoLargerThanItsBox() throws {
    let image = try #require(ImageThumbnail.decode(try Self.png(width: 400, height: 200), maximumPixelSize: 100))
    #expect(image.pixelWidth == 100 && image.pixelHeight == 50)
    let small = try #require(ImageThumbnail.decode(try Self.png(width: 40, height: 30), maximumPixelSize: 100))
    #expect(small.pixelWidth <= 100 && small.pixelHeight <= 100)
  }

  @Test func whatIsNotAnImageIsUndecodable() {
    #expect(ImageThumbnail.decode(Data("<html>not an image</html>".utf8), maximumPixelSize: 100) == nil)
    #expect(ImageThumbnail.decode(Data(), maximumPixelSize: 100) == nil)
  }

  @Test func anImageThatDeclaresMorePixelsThanTheCapIsRefused() throws {
    let data = try Self.png(width: 400, height: 200)
    #expect(ImageThumbnail.decode(data, maximumPixelSize: 100, maximumPixels: 400 * 200 - 1) == nil)
    #expect(ImageThumbnail.decode(data, maximumPixelSize: 100, maximumPixels: 400 * 200) != nil)
  }
}

/// The image loader shares the stub with the loader tests, so it runs in their serialized suite.
extension PublicHTTPSLoaderTests {
  @Test func theImageLoaderDecodesWhatItLoadsAndReportsWhyItFailed() async throws {
    StubHTTPS.reset([
      "img.example.com": .body(
        status: 200, headers: ["Content-Type": "image/png"], try ImageThumbnailTests.png(width: 64, height: 64)),
      "page.example.com": .body(status: 200, headers: ["Content-Type": "text/html"], Data("<html></html>".utf8)),
    ])
    let images = PublicImageLoader(
      loader: PublicHTTPSLoader(
        userAgent: "Astrenza/0.1", timeout: 20, protocolClasses: [StubHTTPS.self], resolver: StubResolver()))
    let image = try await images.image(at: try #require(URL(string: "https://img.example.com/a")), maximumPixelSize: 32)
    #expect(image.pixelWidth == 32)
    await #expect(throws: ImageLoadError.undecodable) {
      _ = try await images.image(at: try #require(URL(string: "https://page.example.com/a")), maximumPixelSize: 32)
    }
    await #expect(throws: ImageLoadError.load(.notAPublicHost)) {
      _ = try await images.image(at: try #require(URL(string: "https://printer.local/a")), maximumPixelSize: 32)
    }
    #expect(StubHTTPS.requests.compactMap { $0.url?.host } == ["img.example.com", "page.example.com"])
  }
}
