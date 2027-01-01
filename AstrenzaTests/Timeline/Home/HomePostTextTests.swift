import HomeTimeline
import NostrKit
import SwiftUI
import Testing
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A post's text in a list (docs/spec.md, "A post in a list"), measured on the real row at the widths and Dynamic Type
/// sizes of `HomeResolverLayoutTests`. Heights are compared with others of the same machine, so the tests hold whatever
/// the text layout of the OS.
@MainActor @Suite(.serialized)
struct HomePostTextTests {
  static let author = HomeFixtures.key(1)
  static let friend = HomeFixtures.key(2)

  static func height(_ event: Event, context: [Event] = [], _ width: CGFloat, _ size: DynamicTypeSize) throws -> CGFloat
  {
    var home = HomeMaterializer(authors: [author])
    _ = home.start([event], context: context, cut: false)
    return HomeResolverLayoutTests.height(try #require(home.post(event.id)), width: width, size: size)
  }

  /// Ten lines show whole; from eleven on the row is ten lines and "Read more", however long the text, already in the
  /// first measure.
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func aTextFoldsPastTenLines(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = HomeRepostLayoutTests.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    var heights: [Int: CGFloat] = [:]
    for lines in [8, 9, 10, 11, 12, 200] {
      let text = (1...lines).map { "L\($0)" }.joined(separator: "\n")
      heights[lines] = try Self.height(HomeFixtures.event(Self.author, Int64(lines), content: text), width, size)
    }
    let (eight, nine, ten) = (heights[8] ?? 0, heights[9] ?? 0, heights[10] ?? 0)
    #expect(nine > eight && abs((ten - nine) - (nine - eight)) < 0.5, "\(heights)")
    let more = HomeQuoteCardLayoutTests.scaled(TimelineLayoutPolicy.readMoreHeight, .subheadline, size)
    #expect(abs((heights[11] ?? 0) - ten - more) < 0.5, "\(heights)")
    #expect(heights[12] == heights[11] && heights[200] == heights[11], "\(heights)")
    let paragraph = String(repeating: "a long paragraph that wraps ", count: 300)
    #expect(try Self.height(HomeFixtures.event(Self.author, 999, content: paragraph), width, size) == heights[11])
  }

  /// A person's stored name is text of the row, so a text can wrap differently once it arrives; the row's layout says
  /// so (`HomeRowLayout.mentions`), and with it the timeline declares the change.
  @Test func aMentionTakesTheRoomOfItsName() throws {
    let saved = HomeRepostLayoutTests.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    let uri = try NostrURI.uri(for: .npub(Self.friend))
    let event = HomeFixtures.event(Self.author, 100, content: Array(repeating: uri, count: 8).joined(separator: " "))
    let unknown = try Self.height(event, 402, .large)
    let named = try Self.height(event, context: [HomeFixtures.profile(Self.friend, 1, name: "Bo")], 402, .large)
    #expect(named < unknown)
  }

  @Test func onlyWebLinksPeopleNotesAndHashtagsOpen() throws {
    let id = HomeFixtures.event(Self.author, 1).id
    let web = try #require(URL(string: "HTTPS://example.com/page"))
    #expect(HomeTextLink(web) == .web(web))
    #expect(HomeTextLink.url(of: .mention(Self.friend)).flatMap(HomeTextLink.init) == .author(Self.friend))
    let article = EventCoordinate(kind: PostKinds.article, pubkey: Self.friend, identifier: "on-boats")
    let hints = NoteHints(explicit: ["wss://relay.example"], author: Self.friend)
    for (post, hints) in [(PostName.id(id), NoteHints()), (.id(id), hints), (.address(article), hints)] {
      let link = HomeTextLink.url(of: .note(post, hints: hints)).flatMap(HomeTextLink.init)
      #expect(link == .note(post, hints), "with where it may be found")
    }
    for (written, tag) in [("#Nostr", "nostr"), ("＃テスト", "テスト"), ("#50%", "50%")] {
      #expect(HomeTextLink.url(of: .hashtag(written)).flatMap(HomeTextLink.init) == .hashtag(tag))
    }
    for other in ["hashtag:", "tel:123", "javascript:alert(1)", "file:///etc/hosts", "nostr:nothing", "example.com"] {
      #expect(HomeTextLink(try #require(URL(string: other))) == nil, "\(other)")
    }
  }

  /// People whose picture is on its way are told apart by colour, also those whose keys begin alike, and keep it.
  @Test func everyKeyHasAColourOfItsOwn() {
    let keys = (1...12).map(HomeFixtures.key)
    let colours = keys.map { TimelineAvatarPlaceholder.color(key: $0).resolve(in: EnvironmentValues()) }
    #expect(Set(colours).count == keys.count)
    #expect(colours == keys.map { TimelineAvatarPlaceholder.color(key: $0).resolve(in: EnvironmentValues()) })
  }
}
