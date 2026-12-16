import HomeTimeline
import ResolverCore
import SwiftUI
import Testing

@testable import Astrenza
@testable import TimelineSources

/// Each resolver's results, and the link card's second growth (decision 0002, "Content-sized rows").
extension HomeResolverLayoutTests {
  /// Each resolver's results for the posts above (pictures are kept in the cache before they are announced).
  static func results(_ resolver: String) -> [ResolveResult] {
    let media = (0..<4).flatMap { index in
      [ImageUse.media, .mediaCell].map { ResolveResult.image("https://media.example.com/\(index).jpg", $0) }
    }
    switch resolver {
    case "nip05": return [.nip05(author, address, .verified)]
    case "avatar": return [.image(avatar, .avatar)]
    case "emoji": return [.image(blob, .emoji), .image(wave, .emoji)]
    case "media": return media
    case "preview":
      return [.preview(page, LinkPreview(title: longTitle, image: pageImage)), .image(pageImage, .preview)]
    case "preview with its picture's size":
      let size = PictureSize(width: 1200, height: 630)
      return [
        .preview(page, LinkPreview(title: longTitle, description: longDescription, image: pageImage, imageSize: size)),
        .image(pageImage, .preview),
      ]
    case "preview without a picture":
      return [.preview(page, LinkPreview(title: longTitle, description: longDescription, image: nil))]
    case "page that names nothing": return [.preview(page, nil)]
    case "picture's size learned":
      return [
        .preview(page, LinkPreview(title: nil, description: longDescription, image: pageImage)),
        .pictureSize(pageImage, pictureSize(width: 4000, height: 30)), .image(pageImage, .preview),
      ]
    default: return []
    }
  }

  static func pictureSize(width: Int, height: Int) -> PictureSize {
    guard let size = PictureSize(width: width, height: height) else { preconditionFailure("\(width) x \(height)") }
    return size
  }

  /// A large card's picture takes the loaded picture's aspect when the page stated none: the second change of its row,
  /// declared like the first; a page that stated its picture's size keeps the card's height whatever loads. The
  /// declared changes do change the height here, so the test above is not passing on a layout that never changes.
  @Test(arguments: sizes, widths)
  func aLearnedPictureSizeIsADeclaredChangeUnlessThePageStatedIt(size: DynamicTypeSize, width: CGFloat) throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    display.images = Self.display()
    display.mobileData = false
    let event = HomeFixtures.event(Self.author, 106, content: "read \(Self.page)")
    for stated in [false, true] {
      var home = HomeMaterializer(authors: [Self.author])
      _ = home.start([event], cut: false)
      let plain = try #require(home.post(event.id))
      let statedSize = stated ? PictureSize(width: 1200, height: 630) : nil
      _ = home.apply([.preview(Self.page, LinkPreview(title: "T", image: Self.pageImage, imageSize: statedSize))])
      let large = try #require(home.post(event.id))
      #expect(HomeTimelineSource.layout(of: plain) != HomeTimelineSource.layout(of: large))
      #expect(Self.height(large, width: width, size: size) > Self.height(plain, width: width, size: size))
      _ = home.apply([.pictureSize(Self.pageImage, Self.pictureSize(width: 400, height: 400))])
      let learned = try #require(home.post(event.id))
      let changed = HomeTimelineSource.layout(of: large) != HomeTimelineSource.layout(of: learned)
      #expect(changed == !stated, "stated \(stated)")
      let before = Self.height(large, width: width, size: size)
      let after = Self.height(learned, width: width, size: size)
      if stated {
        #expect(after == before, "stated, width \(width), \(size): \(before) -> \(after) pt")
      } else {
        #expect(after > before, "learned, width \(width), \(size): \(before) -> \(after) pt")
      }
    }
  }
}
