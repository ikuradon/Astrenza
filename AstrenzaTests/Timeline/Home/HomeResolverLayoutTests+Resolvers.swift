import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import Testing

@testable import Astrenza
@testable import TimelineSources

/// Each resolver's results, the link card's second growth and the media box's learned size (decision 0002,
/// "Content-sized rows").
extension HomeResolverLayoutTests {
  /// Reposts whose stored note (the author's own) has parts that resolvers fill: the note's are the same as its own
  /// row's, keyed by the note.
  static var repostedTargets: [(String, Event)] {
    [
      ("a repost of a link", HomeFixtures.event(author, 90, content: "read \(page)")),
      (
        "a repost of a picture without dim",
        HomeFixtures.event(author, 91, content: "no dim https://media.example.com/1.jpg")
      ),
      (
        "a repost of text with emoji",
        HomeFixtures.event(author, 92, tags: [["emoji", "blob", blob]], content: "a :blob:")
      ),
    ]
  }

  static func repost(of target: Event) -> Event {
    HomeFixtures.event(
      author, target.createdAt + 20, kind: 6, tags: [["e", target.id.hex], ["p", target.pubkey.hex]])
  }

  /// Quotes whose stored note (the author's own) has parts that resolvers fill, keyed by the note: a picture without
  /// `dim` (its size is learned), emoji, a picture under a content warning (its size learned while covered changes
  /// nothing); and a repost of a quote of the note with emoji. Each with what the store holds at its first frame.
  static var quotes: [QuoteCase] {
    let picture = HomeFixtures.event(author, 80, content: "no dim https://media.example.com/1.jpg")
    let emoji = HomeFixtures.event(author, 81, tags: [["emoji", "blob", blob]], content: "a :blob: and :blob:")
    let covered = HomeFixtures.event(
      author, 82, tags: [["content-warning", "spoiler"]], content: "covered https://media.example.com/1.jpg")
    let quoting = quote(of: emoji, second: 85)
    return [
      QuoteCase(name: "a quote of a picture without dim", post: quote(of: picture), context: [picture]),
      QuoteCase(name: "a quote of text with emoji", post: quote(of: emoji), context: [emoji]),
      QuoteCase(name: "a quote of a covered picture", post: quote(of: covered), context: [covered]),
      QuoteCase(name: "a repost of a quote", post: repost(of: quoting), context: [quoting, emoji]),
    ]
  }

  /// A quote case: its name, the post, and what the store holds at its first frame.
  struct QuoteCase {
    let name: String
    let post: Event
    let context: [Event]
  }

  static func quote(of note: Event, second: Int64? = nil) -> Event {
    HomeFixtures.event(author, second ?? note.createdAt + 30, tags: [["q", note.id.hex]], content: "quoting")
  }

  /// What a post needs from the store at its first frame: a repost's stored note, a quote's.
  static func context(of name: String) -> [Event] {
    repostedTargets.first { $0.0 == name }.map { [$0.1] } ?? quotes.first { $0.name == name }?.context ?? []
  }

  /// Each resolver's results for the posts above (pictures are kept in the cache before they are announced).
  static func results(_ resolver: String) -> [ResolveResult] {
    // As the app's resolvers bring them: each picture's size, then the picture.
    let sizes = mediaSizes.indices.map { index in
      ResolveResult.pictureSize(
        "https://media.example.com/\(index).jpg", pictureSize(width: mediaSizes[index].0, height: mediaSizes[index].1))
    }
    let media = mediaSizes.indices.flatMap { index in
      [ImageUse.media, .mediaCell].flatMap { use in
        [sizes[index], ResolveResult.image("https://media.example.com/\(index).jpg", use)]
      }
    }
    switch resolver {
    case "nip05": return [.nip05(author, address, .verified)]
    case "nip05 of another": return [.nip05(author, address, .notVerified)]
    case "avatar": return [.image(avatar, .avatar)]
    case "emoji": return [.image(blob, .emoji), .image(wave, .emoji)]
    case "media", "media in mobile data after a tap": return media
    case "media size learned": return sizes
    case "facts ahead": return [.facts(facts)]
    default: return linkResults(resolver)
    }
  }

  /// What the user's preview server says of the pictures before they load.
  private static var facts: [String: PictureFacts] {
    let blurhash = Blurhash("LEHV6nWB2yk8pyo0adR*.7kCMdnj")
    let known = mediaSizes.enumerated().map { index, size in
      ("https://media.example.com/\(index).jpg", pictureSize(width: size.0, height: size.1))
    }
    return Dictionary(uniqueKeysWithValues: known + [(pageImage, pictureSize(width: 4_000, height: 30))])
      .mapValues { PictureFacts(size: $0, blurhash: blurhash) }
  }

  /// The link resolvers' results: the page, then its picture's size and the picture.
  static func linkResults(_ resolver: String) -> [ResolveResult] {
    switch resolver {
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

  /// A single picture's box takes its loaded picture's aspect when its event states no `dim`: a declared change, which
  /// does change the height here (a very wide picture is far lower than the cap box), so the test above is not passing
  /// on a layout that never changes; a picture with `dim`, and a grid, keep their height whatever loads.
  @Test(arguments: sizes, widths)
  func aLearnedMediaSizeIsADeclaredChangeUnlessTheEventStatedIt(size: DynamicTypeSize, width: CGFloat) throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    display.images = Self.display()
    display.mobileData = false
    let wide = "https://media.example.com/1.jpg"
    let cases: [(Event, Bool)] = [
      (HomeFixtures.event(Self.author, 102, content: "no dim \(wide)"), true),
      (HomeFixtures.event(Self.author, 101, tags: [["imeta", "url \(wide)", "dim 1200x800"]], content: wide), false),
      (HomeFixtures.event(Self.author, 103, content: "two \(wide) https://media.example.com/0.jpg"), false),
    ]
    for (event, learns) in cases {
      var home = HomeMaterializer(authors: [Self.author])
      _ = home.start([event], cut: false)
      let first = try #require(home.post(event.id))
      _ = home.apply([.pictureSize(wide, Self.pictureSize(width: 3000, height: 10)), .image(wide, .media)])
      let learned = try #require(home.post(event.id))
      let changed = HomeTimelineSource.layout(of: first) != HomeTimelineSource.layout(of: learned)
      #expect(changed == learns, "\(event.content)")
      let before = Self.height(first, width: width, size: size)
      let after = Self.height(learned, width: width, size: size)
      if learns {
        #expect(after < before, "learned, width \(width), \(size): \(before) -> \(after) pt")
      } else {
        #expect(after == before, "\(event.content), width \(width), \(size): \(before) -> \(after) pt")
      }
    }
  }

  /// A media box never takes its size from the picture cache: whatever pictures the cache holds for a post's media, of
  /// any size, or none, the row measures the same while its layout is the same.
  @Test(arguments: sizes, widths)
  func aMediaBoxNeverTakesItsSizeFromTheCache(size: DynamicTypeSize, width: CGFloat) throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    display.mobileData = false
    let swapped = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
    for (index, pictureSize) in Self.mediaSizes.reversed().enumerated() {
      for use in [ImageUse.media, .mediaCell] {
        swapped.keep(
          Self.picture(width: pictureSize.0, height: pictureSize.1), for: "https://media.example.com/\(index).jpg", use)
      }
    }
    for (name, event) in Self.posts {
      var home = HomeMaterializer(authors: [Self.author])
      _ = home.start([event], cut: false)
      let post = try #require(home.post(event.id))
      display.images = nil
      let empty = Self.height(post, width: width, size: size)
      display.images = Self.display()
      #expect(Self.height(post, width: width, size: size) == empty, "\(name), width \(width), \(size)")
      display.images = swapped
      #expect(Self.height(post, width: width, size: size) == empty, "\(name), width \(width), \(size)")
    }
  }

  /// The planet of a card whose page is on its way takes no room of its own: the card stays as high when the page could
  /// not be read, and when it was and names nothing.
  @Test(arguments: sizes, widths)
  func aLinkCardIsAsHighWithThePlanetAsWithout(size: DynamicTypeSize, width: CGFloat) throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    let page = "https://slow.example.com/story"
    defer {
      (display.images, display.mobileData) = saved
      display.ended(page: page, .read(nil))
    }
    display.images = Self.display()
    display.mobileData = false
    let event = HomeFixtures.event(Self.author, 107, content: "read \(page)")
    var home = HomeMaterializer(authors: [Self.author])
    _ = home.start([event], cut: false)
    let waiting = try #require(home.post(event.id))
    try #require(display.isComing(page: page) && !waiting.resolved.linkRead)
    let height = Self.height(waiting, width: width, size: size)
    display.ended(page: page, .failed)
    #expect(!display.isComing(page: page))
    #expect(Self.height(waiting, width: width, size: size) == height, "not read, width \(width), \(size)")
    display.ended(page: page, .read(nil))
    _ = home.apply([.preview(page, nil)])
    let read = try #require(home.post(event.id))
    #expect(read.resolved.linkRead)
    #expect(Self.height(read, width: width, size: size) == height, "names nothing, width \(width), \(size)")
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
