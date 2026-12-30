#if DEBUG
  import CoreGraphics
  import Foundation
  import HTTPFetch
  import ImageIO
  import NostrCrypto
  import NostrKit
  import Pictures
  import ResolverCore
  import Resolvers
  import Synchronization
  import UniformTypeIdentifiers

  /// Pictures for the fixture accounts and the tests: files in a temporary directory, and a server in memory
  /// (`FixturePictureServer`). With `-AstrenzaFixturePicker synthetic` the composer's button adds a synthetic picture
  /// instead of opening the system's picker, whose photos and buttons differ from one simulator to the next. With
  /// `silent` it does too, and the server takes half of the first picture and then says nothing more.
  final class FixturePictures: PictureServerSetting, Sendable {
    static let argument = "-AstrenzaFixturePicker"
    static let replacesPicker = ProcessInfo.processInfo.arguments.contains(argument)
    private static let count = Mutex(0)

    let server = FixturePictureServer(taken: show)
    /// The addresses under which posted files were kept for the lists.
    let kept = Mutex<[String]>([])
    private let directory: URL
    private let named = Mutex<[PublicKey: String]>([:])

    /// Starts empty.
    init(name: String = "FixturePictures") {
      directory = URL.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
      try? FileManager.default.removeItem(at: directory)
      server.setSilent(UserDefaults.standard.string(forKey: "AstrenzaFixturePicker") == "silent")
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func pictureServer(of account: PublicKey) -> String? { named.withLock { $0[account] } }
    func savePictureServer(_ name: String, of account: PublicKey) { named.withLock { $0[account] = name } }

    func pictures(of account: PublicKey) throws -> PostPictures {
      let folder = directory.appending(path: account.hex, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let server = server
      return PostPictures(
        files: DraftPictureFiles(directory: folder), setting: self,
        uploader: PictureUploader { upload, url throws(HTTPSLoadError) in try await server.receive(upload, url) },
        keep: { _, address in self.kept.withLock { $0.append(address) } })
    }

    func removeAll(of account: PublicKey) {
      named.withLock { $0[account] = nil }
      try? FileManager.default.removeItem(at: directory.appending(path: account.hex))
    }

    /// The fixture loads no pictures: its lists show those that were uploaded from here.
    private static func show(_ file: Data, _ url: String) async {
      guard replacesPicker, let picture = ImageThumbnail.decode(file, maximumPixelSize: 1320) else { return }
      await keep(picture, for: url)
    }

    /// The lists show the pictures that are kept, and that the others are on their way.
    @MainActor @discardableResult static func awaitsPictures() -> ImageCache {
      let images =
        ResolverDisplay.shared.images
        ?? ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { (_, _) -> Data? in nil }
      ResolverDisplay.shared.images = images
      FixtureWaits.picturesCome()
      return images
    }

    @MainActor static func keep(_ picture: DecodedImage, for url: String, as uses: [ImageUse] = [.media, .mediaCell]) {
      let images = awaitsPictures()
      for use in uses { images.keep(picture, for: url, use) }
    }

    /// The lists show the picture of that number for `url`, as if it had been loaded.
    @MainActor static func keepPicture(_ number: Int, for url: String) {
      guard let picture = photo(number).flatMap({ ImageThumbnail.decode($0, maximumPixelSize: 1320) }) else { return }
      keep(picture, for: url)
    }

    /// Another picture each time, with a place and a camera in it as a photo has them.
    static func next() -> ComposerPictures.Pick {
      let number = count.withLock { count in
        count += 1
        return count
      }
      return { pick(number) }
    }

    static func pick(_ number: Int) -> Result<PreparedPicture, PictureProblem> {
      guard let photo = photo(number) else { return .failure(.unreadable) }
      return Result { () throws(PictureProblem) in try PreparedPicture(redrawing: photo) }
    }

    /// Hills under a sky, in the colours and the shape of its number.
    static func photo(_ number: Int) -> Data? {
      let (width, height) = number.isMultiple(of: 2) ? (900, 1200) : (1600, 1200)
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { return nil }
      let hue = CGFloat(number % 4) / 4
      context.setFillColor(CGColor(srgbRed: 0.4 + hue / 2, green: 0.7, blue: 0.95 - hue / 2, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      for hill in 0..<3 {
        let size = CGFloat(width) * (1.1 - CGFloat(hill) * 0.2)
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.55 - CGFloat(hill) * 0.13, blue: 0.3, alpha: 1))
        context.fillEllipse(
          in: CGRect(x: CGFloat(hill * width / 3) - size / 3, y: -size * 0.65, width: size, height: size))
      }
      let data = NSMutableData()
      guard let image = context.makeImage(),
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
      else { return nil }
      let properties: [CFString: Any] = [
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic Camera"],
      ]
      CGImageDestinationAddImage(destination, image, properties as CFDictionary)
      return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
  }
#endif
