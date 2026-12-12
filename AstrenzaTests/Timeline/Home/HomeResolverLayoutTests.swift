import CoreGraphics
import DebugTimelineWorld
import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// A layout test per resolver (decision 0002, "Resolvers"; plan 4.5 a): what each resolver brings draws inside a box
/// the row reserved from its first frame, so the measured height of the real row is the same, to the pixel, before and
/// after. Each case starts from the row as first shown and applies one resolver's results, then all of them, at the
/// widths of an iPhone SE (3rd generation), an iPhone 17 Pro and the narrowest width, at the default and a large
/// Dynamic Type size. The pictures are extreme on purpose (very tall, very wide, tiny), and so are the texts. The test
/// compares heights measured on the same machine, so it holds whatever the text layout of the OS.
@MainActor @Suite(.serialized)
struct HomeResolverLayoutTests {
  nonisolated static let widths: [CGFloat] = [375, 402, 320]
  nonisolated static let sizes: [DynamicTypeSize] = [.large, .xxxLarge]

  static let author = HomeFixtures.key(1)
  static let avatar = "https://img.example.com/avatar.png"
  static let blob = "https://img.example.com/blob.png"
  static let wave = "https://img.example.com/wave.png"
  static let page = "https://example.com/a-page-with-a-long-path/that-wraps/when-it-is-shown"
  static let pageImage = "https://img.example.com/page.png"
  static let address = NIP05Address.valid("someone@example.com")
  static let longTitle = String(repeating: "A very long page title that the card clamps to two lines ", count: 6)

  /// The profile: a long name with emoji, an avatar, a NIP-05 address.
  static var profile: Event {
    HomeFixtures.event(
      author, 50, kind: 0, tags: [["emoji", "blob", blob], ["emoji", "wave", wave]],
      content: #"{"display_name":"A rather long display name :blob::wave: with :blob: emoji in it :wave:","#
        + #""picture":"\#(avatar)","nip05":"\#(address)"}"#)
  }

  /// One post per part a resolver fills: text with emoji, a single picture with and without `dim`, galleries of two,
  /// three and four, a link, and all of them at once.
  static var posts: [(String, Event)] {
    let emoji: [NostrKit.Tag] = [["emoji", "blob", blob], ["emoji", "wave", wave]]
    let media = (0..<4).map { "https://media.example.com/\($0).jpg" }
    let emojiText = (0..<30).map { $0 % 3 == 0 ? ":blob:" : $0 % 3 == 1 ? "words around" : ":wave:" }.joined(
      separator: " ")
    return [
      ("text with emoji", HomeFixtures.event(author, 100, tags: emoji, content: emojiText)),
      (
        "a picture with dim",
        HomeFixtures.event(
          author, 101, tags: [["imeta", "url \(media[0])", "dim 1200x800"]], content: "with dim \(media[0])")
      ),
      ("a picture without dim", HomeFixtures.event(author, 102, content: "no dim \(media[1])")),
      ("two pictures", HomeFixtures.event(author, 103, content: "two \(media[0]) \(media[1])")),
      ("three pictures", HomeFixtures.event(author, 104, content: "three \(media[0]) \(media[1]) \(media[2])")),
      ("four pictures", HomeFixtures.event(author, 105, content: "four " + media.joined(separator: " "))),
      ("a link", HomeFixtures.event(author, 106, content: "read \(page)")),
      (
        "everything",
        HomeFixtures.event(
          author, 107, tags: emoji + [["imeta", "url \(media[2])", "dim 300x2000"]],
          content: "\(emojiText) \(media[2]) \(page)")
      ),
    ]
  }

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
    default: return []
    }
  }

  static let resolvers = ["profile", "nip05", "avatar", "emoji", "media", "preview", "mobile data"]
  /// The resolvers that fill a part of the stored profile's name line.
  static let profileResolvers: Set<String> = ["nip05", "avatar"]

  /// A picture of `width` x `height` pixels.
  static func picture(width: Int, height: Int) -> DecodedImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
      UIColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1).setFill()
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    guard let cgImage = image.cgImage else { preconditionFailure("no picture of \(width) x \(height)") }
    return DecodedImage(cgImage: cgImage)
  }

  /// The app's display with every picture in its cache: tall, wide and tiny ones.
  static func display() -> ImageCache {
    let cache = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
    cache.keep(picture(width: 40, height: 2000), for: avatar, .avatar)
    cache.keep(picture(width: 3000, height: 20), for: blob, .emoji)
    cache.keep(picture(width: 2, height: 2), for: wave, .emoji)
    cache.keep(picture(width: 4000, height: 30), for: pageImage, .preview)
    for (index, size) in [(10, 3000), (3000, 10), (1, 1), (800, 600)].enumerated() {
      for use in [ImageUse.media, .mediaCell] {
        cache.keep(picture(width: size.0, height: size.1), for: "https://media.example.com/\(index).jpg", use)
      }
    }
    return cache
  }

  static func height(_ post: HomePost, width: CGFloat, size: DynamicTypeSize) -> CGFloat {
    let cache = RowHeightCache(key: .init(dynamicTypeSize: size, width: width), scale: 3)
    return cache.measure(TimelineRowModel(id: TimelineRowID(post.id.hex), content: .post(post)))
  }

  @Test(arguments: sizes, widths)
  func everyResolverKeepsTheRowsHeight(size: DynamicTypeSize, width: CGFloat) throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    display.images = nil
    display.mobileData = false
    for (name, event) in Self.posts {
      for resolver in Self.resolvers + ["all"] {
        var home = HomeMaterializer(authors: [Self.author])
        _ = home.start([event], cut: false)
        display.images = nil
        display.mobileData = false
        // The badge and the avatar fill the name line of a stored profile: it is there before they resolve.
        let onProfile = Self.profileResolvers.contains(resolver)
        if onProfile { _ = home.ingest([Self.profile]) }
        let first = try #require(home.post(event.id))
        let before = Self.height(first, width: width, size: size)
        let applied = resolver == "all" ? Self.resolvers : [resolver]
        // Every picture is in the cache once any resolver ran: a row draws what the cache holds.
        display.images = Self.display()
        if applied.contains("profile"), !onProfile { _ = home.ingest([Self.profile]) }
        var changed: [EventID] = []
        for name in applied { changed += home.apply(Self.results(name)) }
        if onProfile { #expect(changed == [event.id], "\(name), \(resolver): the resolver changed nothing") }
        display.mobileData = applied.contains("mobile data")
        let resolved = try #require(home.post(event.id))
        let after = Self.height(resolved, width: width, size: size)
        #expect(after == before, "\(name), \(resolver), width \(width), \(size): \(before) -> \(after) pt")
      }
    }
  }

  /// A note and a display name that repeat one emoji thousands of times (the name cut to its cap) are measured like any
  /// other row, and their pictures change nothing: the row draws the first `HomeEmojiText.maximumDrawn` as pictures and
  /// the rest as text.
  @Test func aNoteAndANameWithThousandsOfEmojiAreMeasured() throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    display.images = nil
    display.mobileData = false
    let emoji: [NostrKit.Tag] = [["emoji", "blob", Self.blob]]
    let many = String(repeating: ":blob: ", count: 5_000)
    let name = HomeFixtures.event(
      Self.author, 50, kind: 0, tags: emoji, content: #"{"display_name":"\#(many)"}"#)
    let event = HomeFixtures.event(Self.author, 100, tags: emoji, content: many)
    var home = HomeMaterializer(authors: [Self.author])
    _ = home.start([event], context: [name], cut: false)
    let post = try #require(home.post(event.id))
    // The name is cut to the display name cap, 256 bytes (decision 0002, "Content parser"); the text is not.
    #expect(post.profile?.name == String(many.prefix(256)))
    #expect(post.text == String(many.dropLast()))
    let before = Self.height(post, width: 402, size: .large)
    #expect(before > 0)
    display.images = Self.display()
    _ = home.apply([.image(Self.blob, .emoji)])
    let resolved = try #require(home.post(event.id))
    #expect(Self.height(resolved, width: 402, size: .large) == before)
  }

  /// Mobile data mode before anything loaded: the boxes offer their loads inside the same sizes, the avatar's (for it,
  /// the name's emoji and the text's emoji) included, with and without a stored profile.
  @Test(arguments: sizes, widths)
  func theLoadButtonsOfMobileDataModeKeepTheRowsHeight(size: DynamicTypeSize, width: CGFloat) throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    for (name, event) in Self.posts {
      for stored in [false, true] {
        var home = HomeMaterializer(authors: [Self.author])
        _ = home.start([event], context: stored ? [Self.profile] : [], cut: false)
        let post = try #require(home.post(event.id))
        display.images = nil
        display.mobileData = false
        let before = Self.height(post, width: width, size: size)
        display.mobileData = true
        let none = { (_: String, _: ImageUse) in false }
        let avatar = post.waitingForAvatarTap(ready: none, loadable: HomeTimelineSource.isLoadable)
        let text = HomeEmojiText.waitingForTap(
          post.text, emoji: post.emoji, ready: none, loadable: HomeTimelineSource.isLoadable)
        let named = post.profile?.waitingForTap(ready: none, loadable: HomeTimelineSource.isLoadable) ?? []
        #expect(named.count == (stored ? 3 : 0))
        #expect(Set(avatar) == Set(named + text), "\(name): the avatar offers every load")
        if !post.emoji.isEmpty { #expect(text.count == 2, "\(name): the text's emoji wait") }
        let after = Self.height(post, width: width, size: size)
        #expect(after == before, "\(name), profile \(stored), width \(width), \(size): \(before) -> \(after) pt")
      }
    }
  }
}
