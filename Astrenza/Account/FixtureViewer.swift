#if DEBUG
  import CoreGraphics
  import HTTPFetch
  import NostrKit
  import ResolverCore
  import Resolvers

  /// The newest posts of the fixture `account-viewer`: three pictures, the first with a long description and the last a
  /// long strip; a clip alone in its post; and one upright picture.
  extension FixtureTimeline {
    static let viewed: [Event] = [
      viewed(
        author: 2, minutes: 60, "Three pictures.",
        [["wide.jpg", "1600x1200", longWords], ["upright.jpg", "900x1200"], ["strip.jpg", "600x3000", "A strip"]]),
      viewed(author: 3, minutes: 59, "A clip.", [["clip.mp4", "640x360", "The sun, alone"]]),
      viewed(author: 4, minutes: 58, "One picture.", [["alone.jpg", "900x1200", "Hills, upright"]]),
    ]

    static let longWords = (1...30).map { "Line \($0) of what the picture shows." }.joined(separator: "\n")

    @MainActor static func keepViewedPictures() {
      for (number, name) in [(1, "wide"), (2, "upright"), (4, "alone")] {
        FixturePictures.keepPicture(number, for: address("\(name).jpg"))
      }
      guard let strip = strip() else { return }
      for use in [.media, .mediaCell] as [ImageUse] {
        ResolverDisplay.shared.images?.keep(DecodedImage(cgImage: strip), for: address("strip.jpg"), use)
      }
    }

    private static func address(_ name: String) -> String { "https://media.example.com/viewer/\(name)" }

    /// Bands of many colours, five times as high as it is wide.
    private static func strip() -> CGImage? {
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
          data: nil, width: 300, height: 1_500, bitsPerComponent: 8, bytesPerRow: 0, space: space,
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { return nil }
      for band in 0..<15 {
        let share = CGFloat(band) / 15
        context.setFillColor(CGColor(srgbRed: share, green: 0.6, blue: 1 - share, alpha: 1))
        context.fill(CGRect(x: 0, y: band * 100, width: 300, height: 100))
      }
      return context.makeImage()
    }

    /// `media`: for each its name, its size and, if it has one, its description.
    private static func viewed(author: Int, minutes: Int64, _ text: String, _ media: [[String]]) -> Event {
      event(
        author: author, at: start + 39 * 600 + minutes * 60, kind: 1,
        tags: media.map { item in
          Tag(
            ["imeta", "url \(address(item[0]))", "dim \(item[1])", "blurhash LsCIq1eqfjf7?df%fQfjozfjfQfQ"]
              + item.dropFirst(2).map { "alt \($0)" })
        },
        content: ([text] + media.map { address($0[0]) }).joined(separator: "\n"))
    }
  }
#endif
