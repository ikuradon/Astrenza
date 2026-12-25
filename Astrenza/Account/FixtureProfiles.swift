#if DEBUG
  import CoreGraphics
  import HTTPFetch
  import NostrKit
  import ResolverCore

  /// The newest posts of the fixtures `account-banners` and `account-banners-mobile`: by people whose profiles have a
  /// banner, hills with a sky, a white one and a black one. The account's own has hills too. On mobile data all of them
  /// wait for a tap, and none ever loads.
  extension FixtureTimeline {
    static let bannered: [Event] =
      [(2, 60, "hills"), (3, 59, "white"), (4, 58, "black"), (1, -20_000, "own")].flatMap { author, minutes, banner in
        let time = start + 39 * 600 + Int64(minutes) * 60
        // The one with the white banner has no picture, and is a planet.
        let picture = author == 3 ? "" : #""picture":"\#(address("face-\(author).jpg"))","#
        let name = author == 1 ? "Example Reader" : "Example Author \(author)"
        let bio = (1...6).map { "Line \($0) of a synthetic bio, long enough to wrap." }.joined(separator: "\\n")
        return [
          event(
            author: author, at: start + 1, kind: 0, tags: [],
            content: #"{"name":"\#(name)","about":"\#(bio)",\#(picture)"banner":"\#(address("\(banner).jpg"))"}"#),
          event(author: author, at: time, kind: 1, tags: [], content: "A post by somebody with a banner."),
        ]
      }

    @MainActor static func keepBanners() {
      FixturePictures.keepPicture(1, for: address("hills.jpg"))
      FixturePictures.keepPicture(3, for: address("own.jpg"))
      for (name, white) in [("white", 1), ("black", 0)] as [(String, CGFloat)] {
        if let plain = plain(white) { FixturePictures.keep(DecodedImage(cgImage: plain), for: address("\(name).jpg")) }
      }
      for author in [1, 2, 4] {
        guard let face = FixturePictures.photo(author * 2).flatMap({ ImageThumbnail.decode($0, maximumPixelSize: 240) })
        else { continue }
        FixturePictures.keep(face, for: address("face-\(author).jpg"), as: [.avatar])
      }
    }

    private static func address(_ name: String) -> String { "https://media.example.com/profiles/\(name)" }

    private static func plain(_ white: CGFloat) -> CGImage? {
      guard
        let context = CGContext(
          data: nil, width: 1_500, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return nil }
      context.setFillColor(gray: white, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 1_500, height: 500))
      return context.makeImage()
    }
  }
#endif
