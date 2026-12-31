import CoreGraphics
import Foundation
import ImageIO
import ResolverCore
import Testing
import UniformTypeIdentifiers

@testable import Pictures

/// What is left of a picture once it was drawn again (docs/spec.md, "Pictures in a post").
struct PreparedPictureTests {
  private static let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
  private static let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

  /// A picture that is red in its top left quarter, else blue or clear.
  private static func image(width: Int, height: Int, rest: CGColor? = blue) throws -> CGImage {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    if let rest {
      context.setFillColor(rest)
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    context.setFillColor(red)
    context.fill(CGRect(x: 0, y: height / 2, width: width / 2, height: height - height / 2))
    return try #require(context.makeImage())
  }

  private static func encode(
    _ images: [CGImage], _ type: UTType, _ properties: [CFString: Any] = [:]
  ) throws -> Data {
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, type.identifier as CFString, images.count, nil))
    for image in images { CGImageDestinationAddImage(destination, image, properties as CFDictionary) }
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
  }

  private static func prepare(
    _ data: Data, maximumPixels: Int = .max, maximumFileSize: Int = PreparedPicture.maximumFileSize
  ) throws -> PreparedPicture {
    try PreparedPicture(redrawing: data, maximumPixels: maximumPixels, maximumFileSize: maximumFileSize)
  }

  /// The picker's copy of a photo has everything in it that must not leave the device, and nobody else deletes it when
  /// the app is killed.
  @Test func thePickedFileIsGoneOnceItWasRead() throws {
    let file = URL.temporaryDirectory.appending(path: "picture-\(UUID().uuidString)")
    let data = try Self.encode([Self.image(width: 40, height: 20)], .jpeg)
    try data.write(to: file)
    #expect(try PreparedPicture(consuming: file).sha256 == Self.prepare(data).sha256)
    #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    #expect(throws: PictureProblem.unreadable) { try PreparedPicture(consuming: file) }
  }

  /// The colour at a place given in parts of the width and the height, from the top left.
  private static func isRed(_ picture: PreparedPicture, _ across: Double, _ down: Double) throws -> Bool {
    let source = try #require(CGImageSourceCreateWithData(picture.file as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let (width, height) = (Double(image.width), Double(image.height))
    context.draw(image, in: CGRect(x: -across * width, y: -(1 - down) * height, width: width, height: height))
    let pixel = try #require(context.data).load(as: (UInt8, UInt8, UInt8, UInt8).self)
    return pixel.0 > 200 && pixel.2 < 60
  }

  /// A photo as a phone writes it, lying on its side, with where and when it was taken and by which camera.
  @Test func nothingButThePixelsIsLeftOfAPhoto() throws {
    let marks = ["SecretCamera", "SecretOwner", "SecretPlace", "2031:02:03 04:05:06", "SecretSerial"]
    let photo = try Self.encode(
      [try Self.image(width: 3000, height: 1500)], .jpeg,
      [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyTIFFDictionary: [
          kCGImagePropertyTIFFMake: marks[0], kCGImagePropertyTIFFArtist: marks[1],
          kCGImagePropertyTIFFDateTime: marks[3],
        ],
        kCGImagePropertyExifDictionary: [
          kCGImagePropertyExifDateTimeOriginal: marks[3], kCGImagePropertyExifBodySerialNumber: marks[4],
        ],
        kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: marks[2]],
        kCGImagePropertyGPSDictionary: [
          kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 45.25,
          kCGImagePropertyGPSLongitudeRef: "E",
        ],
      ])
    #expect(marks.allSatisfy { photo.range(of: Data($0.utf8)) != nil }, "the photo carries nothing to remove")

    let picture = try Self.prepare(photo)
    #expect(marks.allSatisfy { picture.file.range(of: Data($0.utf8)) == nil })
    let source = try #require(CGImageSourceCreateWithData(picture.file as CFData, nil))
    let left = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect(left[kCGImagePropertyGPSDictionary] == nil && left[kCGImagePropertyIPTCDictionary] == nil)
    let exif = left[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
    let sizes = [
      kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace,
    ]
    #expect(Set(exif.keys).isSubset(of: sizes), "\(exif.keys)")

    // Turned upright, a quarter clockwise: what was at the top left is at the top right.
    #expect(picture.mediaType == "image/jpeg" && picture.width == 1024 && picture.height == 2048)
    #expect(left[kCGImagePropertyOrientation] as? Int ?? 1 == 1)
    #expect(try Self.isRed(picture, 0.75, 0.25) && !Self.isRed(picture, 0.25, 0.25) && !Self.isRed(picture, 0.75, 0.75))
  }

  /// Others see it until the picture has loaded: the same colours in the same places, turned with it.
  @Test func aPictureComesWithItsBlurhash() throws {
    let photo = try Self.encode(
      [try Self.image(width: 3000, height: 1500)], .jpeg, [kCGImagePropertyOrientation: 6])
    let picture = try Self.prepare(photo)
    let blurhash = try #require(picture.blurhash.flatMap { Blurhash($0) })
    let pixels = blurhash.pixels(width: 4, height: 8)
    func red(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * 4 + x) * 4] }
    func blue(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * 4 + x) * 4 + 2] }
    // Red at the top right, as in the picture. So few waves leave a trace of it below.
    #expect(red(3, 0) > 200 && blue(3, 0) < 120, "\(red(3, 0)), \(blue(3, 0))")
    for (x, y) in [(0, 0), (0, 7), (3, 7)] { #expect(blue(x, y) > 200 && red(x, y) < 150, "\(x), \(y)") }
    #expect(blurhash.text.count == 28 && blurhash.text.hasPrefix("T"))
  }

  @Test func onlyAPictureOneCanSeeThroughStaysAPNG() throws {
    let clear = try Self.prepare(Self.encode([Self.image(width: 40, height: 20, rest: nil)], .png))
    #expect(clear.mediaType == "image/png" && clear.width == 40 && clear.height == 20)
    let source = try #require(CGImageSourceCreateWithData(clear.file as CFData, nil))
    #expect(CGImageSourceCreateImageAtIndex(source, 0, nil).map(\.alphaInfo) != CGImageAlphaInfo.none)
    let screenshot = try Self.prepare(Self.encode([Self.image(width: 40, height: 20)], .png))
    #expect(screenshot.mediaType == "image/jpeg")
    #expect(clear.sha256.count == 64 && clear.sha256 != screenshot.sha256)
  }

  @Test func aMovingPictureStandsStill() throws {
    let frames = [try Self.image(width: 40, height: 20), try Self.image(width: 40, height: 20, rest: Self.red)]
    let picture = try Self.prepare(Self.encode(frames, .gif))
    let source = try #require(CGImageSourceCreateWithData(picture.file as CFData, nil))
    #expect(CGImageSourceGetCount(source) == 1 && picture.mediaType == "image/jpeg")
    #expect(picture.lost == .movement)
    #expect(try Self.prepare(Self.encode(frames, .tiff)).lost == nil, "two pages do not move")
    #expect(try Self.isRed(picture, 0.25, 0.25) && !Self.isRed(picture, 0.75, 0.75))
  }

  @Test func whatCannotBePostedSaysWhy() throws {
    #expect(throws: PictureProblem.unreadable) { try Self.prepare(Data("not a picture".utf8)) }
    let picture = try Self.encode([Self.image(width: 1600, height: 800)], .png)
    #expect(throws: PictureProblem.unreadable) { try Self.prepare(picture.prefix(200)) }
    #expect(throws: PictureProblem.tooLarge) { try Self.prepare(picture, maximumPixels: 1600 * 800 - 1) }
    #expect(throws: PictureProblem.tooLarge) { try Self.prepare(picture, maximumFileSize: 100) }
    let whole = try Self.prepare(picture)
    let small = try Self.prepare(picture, maximumFileSize: whole.file.count - 1)
    #expect(whole.width == 1600 && small.width < 1600 && small.file.count < whole.file.count)
  }
}
