import HomeTimeline
import NostrKit
import RelayCore
import StoreCore
import SwiftUI
import Sync
import Testing

@testable import Astrenza
@testable import TimelineSources

/// "Nothing but text" (docs/spec.md, "The far side of the moon"): the rows of Home as words.
@MainActor @Suite(.serialized)
struct PlainPostTests {
  typealias Fix = HomeFixtures
  private static let writer = Fix.key(1)
  private static let quoted = Fix.event(Fix.key(2), 50, content: "the quoted words")

  /// One with everything in it that has a colour or a picture.
  private static let full = Fix.event(
    writer, 100,
    tags: [
      ["emoji", "wave", HomeResolverLayoutTests.wave], ["q", quoted.id.hex],
      ["imeta", "url https://media.example.com/a.jpg", "dim 1200x800", "blurhash LEHV6nWB2yk8pyo0adR*.7kCMdnj"],
    ],
    content: """
      Hello :wave: #nostr https://example.com/page https://media.example.com/a.jpg
      """)

  private static func post(_ event: Event, _ known: [Event] = []) throws -> HomePost {
    var home = HomeMaterializer(authors: [writer])
    _ = home.start([event], cut: false)
    _ = home.ingest(known)
    return try #require(home.post(event.id))
  }

  /// What a cell draws, without its marks for UIKit: an `ImageRenderer` draws a sign of its own in their place.
  private static func row(
    _ post: HomePost, look: RowLook = RowLook().plain, size: DynamicTypeSize = .large, writer: AccountWriter? = nil
  ) -> some View {
    HomePostRowContent(post: post)
      .environment(\.rowLook, look)
      .environment(\.accountWriter, writer)
      .dynamicTypeSize(size)
      .frame(width: 375)
  }

  /// Four bytes for each of its pixels.
  private static func pixels(_ row: some View) throws -> [UInt8] {
    let image = try #require(ImageRenderer(content: row.background(.white)).cgImage)
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = try #require(
      CGContext(
        data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bytes
  }

  private static func hasColour(_ pixels: [UInt8]) -> Bool {
    stride(from: 0, to: pixels.count, by: 4).contains { at in
      let parts = pixels[at..<(at + 3)]
      return (parts.max() ?? 0) - (parts.min() ?? 0) > 12
    }
  }

  @Test func aRowHasNoPictureAndNoColour() throws {
    let name = Fix.event(Self.writer, 10, kind: 0, content: #"{"name":"Vega","picture":"https://example.com/v.png"}"#)
    let post = try Self.post(Self.full, [name, Self.quoted])
    #expect(post.quotedPost != nil && post.quote != nil)
    let (usual, plain) = (try Self.pixels(Self.row(post, look: RowLook())), try Self.pixels(Self.row(post)))
    #expect(Self.hasColour(usual) && !Self.hasColour(plain))
  }

  /// What a tap opens is no matter of the look.
  @Test func whatATextLeadsToIsALinkStill() throws {
    let runs: [HomeTextRun] = [
      .link(label: "example.com", url: "https://example.com"), .mention(Self.writer), .hashtag("#nostr"),
      .note(.id(Self.quoted.id)),
    ]
    for run in runs {
      let link = HomeRichText.attributed(run, names: [:], isPlain: true).link
      #expect(link != nil && link == HomeTextLink.url(of: run), "\(run)")
    }
  }

  @Test func aWarningCoversItUntilItIsOpened() throws {
    let posts = try ["the end of the film", "another end of it"].map { words in
      try Self.post(Fix.event(Self.writer, 100, tags: [["content-warning", "spoiler"]], content: words))
    }
    #expect(posts[0].isCovered && posts[1].isCovered)
    let covered = try posts.map { try Self.pixels(Self.row($0)) }
    #expect(covered[0] == covered[1])
    let opened = try posts.map { post in
      var post = post
      post.isRevealed = true
      return try Self.pixels(Self.row(post))
    }
    #expect(opened[0] != opened[1])
  }

  /// Somebody was muted, or a post hidden, while a row that quotes them was on the screen.
  @Test func aQuoteMutedWhileItShowsSaysOnlyThat() throws {
    let name = Fix.event(Fix.key(2), 10, kind: 0, content: #"{"name":"Rigel"}"#)
    var post = try Self.post(Self.full, [name, Self.quoted])
    #expect(PlainCard.opens(post) == .id(Self.quoted.id))
    let shown = try Self.pixels(Self.row(post))
    post.card?.isDimmed = true
    #expect(PlainCard.opens(post) == nil)
    let muted = try Self.pixels(Self.row(post))
    // As one that was muted all along.
    post = try Self.post(Self.full)
    post.card?.state = .muted
    #expect(try muted != shown && muted == Self.pixels(Self.row(post)))
  }

  /// Who wrote it and what it quotes come late.
  @Test(arguments: [DynamicTypeSize.large, .accessibility5])
  func whatArrivesLateChangesNoHeight(size: DynamicTypeSize) throws {
    var post = try Self.post(Self.full)
    func height() -> CGFloat {
      UIHostingController(rootView: Self.row(post, size: size))
        .sizeThatFits(in: CGSize(width: 375, height: CGFloat.greatestFiniteMagnitude)).height
    }
    var heights = [height()]
    post.profile = HomeProfile(name: String(repeating: "A long name ", count: 9), picture: nil)
    heights.append(height())
    for state in [HomeCardNote.State.notFound, .failed, .muted] {
      post.card?.state = state
      heights.append(height())
    }
    post = try Self.post(Self.full, [Self.quoted])
    heights.append(height())
    #expect(Set(heights).count == 1, "\(heights)")
  }

  @Test func whatWasNotSentSaysSo() throws {
    let post = try Self.post(Fix.event(Self.writer, 100, content: "words"))
    let writer = AccountWriter(
      account: Self.writer, activity: OwnActivityModel(account: Self.writer), backend: FakeBackend())
    let sent = try Self.pixels(Self.row(post, writer: writer))
    let refused = OutboxRelay(relay: RelayURL("wss://relay.example.com"), progress: .refused, reason: "no")
    writer.follow([
      post.id: OutboxItem(
        OutboxEntry(
          event: Fix.event(Self.writer, 100, content: "words"), createdAt: 1, relays: [refused], isPlanned: true))
    ])
    #expect(writer.isUnsent(post))
    let unsent = try Self.pixels(Self.row(post, writer: writer))
    #expect(unsent != sent && !Self.hasColour(unsent))
  }
}
