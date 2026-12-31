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
@testable import TimelineSources

/// A layout test per resolver (decision 0002, "Resolvers" and "Content-sized rows"; plan 4.5 a): what each resolver
/// brings either draws inside the sizes the row already has, so the measured height of the real row is the same, to the
/// pixel, before and after, or changes the row's layout (`HomeRowLayout`), which the timeline declares in the batch
/// that applies it. Only a link card's preview and its picture's size, and the loaded size of a single picture without
/// `imeta dim`, may do the latter (`declared`). Each case starts from the row
/// as first shown and applies one resolver's results, then all of them, at the widths of an iPhone SE (3rd generation),
/// an iPhone 17 Pro and the narrowest width, at the default and a large Dynamic Type size. The pictures are extreme on
/// purpose (very tall, very wide, tiny), and so are the texts. The test compares heights measured on the same machine,
/// so it holds whatever the text layout of the OS. A quote's and a repost's card go through every state (decision 0002,
/// "Resolvers", by-id reads): a long note by an author with a long name, not found, failed, deleted, a content warning,
/// an unsupported kind, and the load button of mobile data mode. A quote card's reveal and its note's deletion after it
/// showed are `HomeQuoteCardLayoutTests`'.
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
  static let longDescription = String(repeating: "A long description of the page, clamped as well ", count: 8)

  /// The profile: a long name with emoji and another one after it, an avatar, a NIP-05 address, and zaps.
  static var profile: Event {
    HomeFixtures.event(
      author, 50, kind: 0, tags: [["emoji", "blob", blob], ["emoji", "wave", wave]],
      content: #"{"display_name":"A rather long display name :blob::wave: with :blob: emoji in it :wave:","#
        + #""name":"someone","picture":"\#(avatar)","nip05":"\#(address)","lud16":"\#(address)"}"#)
  }

  /// The author of the notes the cards show, and their profile's very long name.
  static let cardAuthor = HomeFixtures.key(7)
  static var cardProfile: Event {
    HomeFixtures.event(
      cardAuthor, 50, kind: 0,
      content: #"{"name":"\#(String(repeating: "An author with a very long name ", count: 12))"}"#)
  }

  /// The note a card shows: far longer than the card's four lines.
  static var cardNote: Event {
    HomeFixtures.event(
      cardAuthor, 40,
      content: (0..<40).map { "A long quoted line \($0) that wraps on a narrow card" }.joined(separator: "\n"))
  }

  /// The card resolvers that bring a note of their own (the reference names its id, the hash of the event).
  static func cardTarget(_ resolver: String) -> Event {
    switch resolver {
    case "content warning":
      HomeFixtures.event(
        cardAuthor, 41, tags: [["content-warning", String(repeating: "a very long reason ", count: 20)]],
        content: "covered")
    case "unsupported":
      HomeFixtures.event(cardAuthor, 42, kind: 1068, content: "a poll")
    case "an article":
      HomeFixtures.event(
        cardAuthor, 43, kind: PostKinds.article,
        tags: [["d", "a"], ["title", String(repeating: "A long title ", count: 12)], ["summary", "One line."]])
    default: cardNote
    }
  }

  /// The posts with a card, built for each card resolver's note.
  static let cardPosts = ["a quote", "a repost"]

  static func cardPost(_ name: String, of target: Event) -> Event {
    name == "a quote"
      ? HomeFixtures.event(
        author, 108, tags: [["q", target.articleAddress?.description ?? target.id.hex]], content: "quoting a note")
      : HomeFixtures.event(author, 109, kind: 6, tags: [["e", target.id.hex], ["p", target.pubkey.hex]])
  }

  /// One post per part a resolver fills: text with emoji, a single picture with and without `dim` (a very wide and a
  /// very tall one), grids of two, three, four and five, a landscape pair with `dim`, a link, all of them at once, a
  /// quote and a repost.
  static var posts: [(String, Event)] {
    let emoji: [NostrKit.Tag] = [["emoji", "blob", blob], ["emoji", "wave", wave]]
    let media = (0..<5).map { "https://media.example.com/\($0).jpg" }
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
      ("a tall picture without dim", HomeFixtures.event(author, 110, content: "tall \(media[0])")),
      ("two pictures", HomeFixtures.event(author, 103, content: "two \(media[0]) \(media[1])")),
      ("three pictures", HomeFixtures.event(author, 104, content: "three \(media[0]) \(media[1]) \(media[2])")),
      ("four pictures", HomeFixtures.event(author, 105, content: "four " + media.prefix(4).joined(separator: " "))),
      ("five pictures", HomeFixtures.event(author, 111, content: "five " + media.joined(separator: " "))),
      (
        "landscape pair with dim",
        HomeFixtures.event(
          author, 112,
          tags: [["imeta", "url \(media[0])", "dim 1600x900"], ["imeta", "url \(media[1])", "dim 1200x400"]],
          content: "pair \(media[0]) \(media[1])")
      ),
      ("a link", HomeFixtures.event(author, 106, content: "read \(page)")),
      (
        "everything",
        HomeFixtures.event(
          author, 107, tags: emoji + [["imeta", "url \(media[2])", "dim 300x2000"]],
          content: "\(emojiText) \(media[2]) \(page)")
      ),
    ] + cardPosts.map { ($0, cardPost($0, of: cardNote)) } + repostedTargets.map { ($0.0, repost(of: $0.1)) }
      + quotes.map { ($0.name, $0.post) }
  }

  static let resolvers = [
    "profile", "nip05", "nip05 of another", "avatar", "emoji", "media", "media size learned", "facts ahead",
    "media in mobile data after a tap", "preview", "preview with its picture's size", "preview without a picture",
    "page that names nothing", "picture's size learned", "mobile data",
  ]
  /// The resolvers that change a link card's layout (`HomeLinkCardLayout`).
  static let linkResolvers: Set<String> = [
    "preview", "preview with its picture's size", "preview without a picture", "picture's size learned", "all",
  ]
  /// The resolvers that bring a media picture's size (`HomeMediaLayout`).
  static let mediaResolvers: Set<String> = [
    "media", "media size learned", "facts ahead", "media in mobile data after a tap", "all",
  ]
  /// The (post, resolver) cases that change the row's layout, which the timeline declares: a link card's form or
  /// picture, a single picture without `dim` (a note's own, the note a repost draws, or the note a quote card draws), and
  /// a repost's or a quote card's note stored (a kind 1, with a content warning or not). Every other case keeps the
  /// row's height to the pixel: a quoted note's author, address, avatar and emoji among them, and a picture under the
  /// quoted note's content warning learning its size.
  static let declared: [String: Set<String>] = [
    "a link": linkResolvers, "everything": linkResolvers, "a picture without dim": mediaResolvers,
    "a tall picture without dim": mediaResolvers, "a repost": ["note", "an article", "content warning", "all"],
    "a quote": ["note", "an article", "content warning", "all"], "a quote of a picture without dim": mediaResolvers,
    "a repost of a link": linkResolvers, "a repost of a picture without dim": mediaResolvers,
  ]
  /// The resolvers that fill a part of the stored profile's name lines.
  static let profileResolvers: Set<String> = ["nip05", "nip05 of another", "avatar"]
  /// Each state of a card: what a lookup or the store brings it. "All" applies the note.
  static let cardResolvers = [
    "note", "an article", "not found", "failed", "deleted", "content warning", "unsupported",
    "not found in mobile data", "failed in mobile data",
  ]

  /// Applies a card resolver: the note (with its author's profile, and for "deleted" its author's deletion) as the
  /// store brings it, or the lookup's end. Returns the posts it changed.
  static func applyCard(_ resolver: String, target: Event, to home: inout HomeMaterializer) -> [EventID] {
    switch resolver {
    case "not found", "not found in mobile data": home.apply([.notes(notFound: [.id(target.id)], failed: [])])
    case "failed", "failed in mobile data": home.apply([.notes(notFound: [], failed: [.id(target.id)])])
    case "deleted":
      home.ingest([cardProfile, HomeFixtures.deletion(cardAuthor, 60, of: [target.id]), target]).resolved
    default: home.ingest([cardProfile, target]).resolved
    }
  }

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
    for (index, size) in mediaSizes.enumerated() {
      for use in [ImageUse.media, .mediaCell] {
        cache.keep(picture(width: size.0, height: size.1), for: "https://media.example.com/\(index).jpg", use)
      }
    }
    return cache
  }

  /// The media pictures in the cache, by URL index: very tall, very wide, tiny, ordinary, very wide.
  static let mediaSizes = [(10, 3000), (3000, 10), (1, 1), (800, 600), (5000, 20)]

  static func height(
    _ post: HomePost, width: CGFloat, size: DynamicTypeSize, look: RowLook = RowLook()
  ) -> CGFloat {
    let cache = RowHeightCache(key: .init(dynamicTypeSize: size, look: look, width: width), scale: 3)
    return cache.measure(TimelineRowModel(id: TimelineRowID(post.id.hex), content: .post(post)))
  }

  @Test(arguments: sizes, widths)
  func everyResolverKeepsTheRowsHeightOrDeclaresTheChange(size: DynamicTypeSize, width: CGFloat) throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    display.images = nil
    display.mobileData = false
    for (name, post) in Self.posts {
      let hasCard = Self.cardPosts.contains(name)
      for resolver in Self.resolvers + (hasCard ? Self.cardResolvers : []) + ["all"] {
        let target = Self.cardTarget(resolver)
        let event = hasCard ? Self.cardPost(name, of: target) : post
        var home = HomeMaterializer(authors: [Self.author])
        _ = home.start([event], context: Self.context(of: name), cut: false)
        display.images = nil
        display.mobileData = false
        // The address's mark and the avatar fill the name lines of a stored profile: it is there before they resolve.
        let onProfile = Self.profileResolvers.contains(resolver)
        if onProfile { _ = home.ingest([Self.profile]) }
        let first = try #require(home.post(event.id))
        let before = Self.height(first, width: width, size: size)
        let applied = resolver == "all" ? Self.resolvers + (hasCard ? ["note"] : []) : [resolver]
        // Every picture is in the cache once any resolver ran: a row draws what the cache holds.
        display.images = Self.display()
        if applied.contains("profile"), !onProfile { _ = home.ingest([Self.profile]) }
        var changed: [EventID] = []
        for name in applied { changed += home.apply(Self.results(name)) }
        if onProfile { #expect(changed == [event.id], "\(name), \(resolver): the resolver changed nothing") }
        for card in applied where Self.cardResolvers.contains(card) {
          let cardChanged = Self.applyCard(card, target: target, to: &home)
          #expect(cardChanged == [event.id], "\(name), \(card): the card did not change")
          #expect(
            Self.shows(home.post(event.id)?.card, card),
            "\(name), \(card): \(String(describing: home.post(event.id)?.card))")
        }
        display.mobileData =
          applied.contains("mobile data") || resolver.hasSuffix("in mobile data")
          || applied.contains("media in mobile data after a tap")
        let resolved = try #require(home.post(event.id))
        let after = Self.height(resolved, width: width, size: size)
        let declared = HomeTimelineSource.layout(of: first) != HomeTimelineSource.layout(of: resolved)
        let expected = Self.declared[name]?.contains(resolver) ?? false
        #expect(declared == expected, "\(name), \(resolver): declared \(declared)")
        if !declared {
          #expect(after == before, "\(name), \(resolver), width \(width), \(size): \(before) -> \(after) pt")
        }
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

extension HomeResolverLayoutTests {
  /// Whether the card shows what the resolver brought.
  private static func shows(_ card: HomeCardNote?, _ resolver: String) -> Bool {
    switch resolver {
    case "note": card?.note?.isSupported == true && card?.note?.profile?.name != nil && card?.note?.text != ""
    case "deleted": card?.note?.isDeleted == true
    case "content warning": card?.note?.contentWarning != nil
    case "an article": card?.note?.kind == PostKinds.article && card?.note?.isSupported == true
    case "unsupported": card?.note?.isSupported == false
    case "not found", "not found in mobile data": card?.state == .notFound
    case "failed", "failed in mobile data": card?.state == .failed
    default: true
    }
  }
}
