import HomeTimeline
import NostrKit
import SwiftUI
import Testing
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// What the card of a quoted or reposted note draws (decision 0002, "Resolvers"): the row's card from the app's
/// display state, the load button's tap, and the drawn card with its button slot reserved in every state. Every
/// state's line read from the card's state is the package's `HomeNoteCardTests`; the card's height in every state is
/// `HomeResolverLayoutTests`'.
@MainActor
struct HomeNoteCardTests {
  static let poster = FixtureData.key(1)
  static let author = FixtureData.key(2)
  static let named = FixtureData.key(3)
  static let noteID = HomeFixtures.event(author, 50).id

  enum Kind: String, CaseIterable { case quote, repost }

  /// A post of `kind` whose card is in `state`; a repost names `named` as its target's author and carries `body` as
  /// its body's note.
  static func post(_ kind: Kind, _ state: HomeCardNote.State, body: HomeRepostedNote? = nil) -> HomePost {
    let card = HomeCardNote(id: noteID, state: state)
    switch kind {
    case .quote:
      return HomePost(
        id: HomeFixtures.event(poster, 100).id, author: poster, createdAt: 100, text: "look",
        quote: noteID, card: card)
    case .repost:
      return HomePost(
        id: HomeFixtures.event(poster, 100, kind: 6).id, author: poster, createdAt: 100, text: "",
        body: .repost(target: noteID, targetAuthor: named, note: body), card: card)
    }
  }

  static func content(_ kind: Kind, _ state: HomeCardNote.State, mobileData: Bool = false) -> HomeNoteCardContent {
    let post = post(kind, state)
    return switch kind {
    case .quote: .quote(post, mobileData: mobileData)
    case .repost: .repost(post, targetAuthor: named, mobileData: mobileData)
    }
  }

  static func note(_ text: String = "the note", name: String? = "Carol", warning: String? = nil, kind: Int = 1)
    -> HomeRepostedNote
  {
    HomeRepostedNote(
      author: author, text: text, profile: name.map { HomeProfile(name: $0, picture: nil) }, contentWarning: warning,
      kind: kind)
  }

  /// The row's card follows the list's mobile data mode: the load button shows only while the mode is on.
  @Test(arguments: Kind.allCases)
  func theRowsCardFollowsTheListsMobileDataMode(kind: Kind) throws {
    let display = ResolverDisplay()
    let post = Self.post(kind, .notFound)
    #expect(try #require(HomeNoteCardContent.card(of: post, display: display)).load == nil)
    display.mobileData = true
    #expect(try #require(HomeNoteCardContent.card(of: post, display: display)).load == Self.noteID)
  }

  /// The row's repost card is built from the card's state and names the repost's target author until the note is
  /// stored; a post without a quote or a repost has no card.
  @Test func theRowsRepostCardComesFromTheCardState() throws {
    let display = ResolverDisplay()
    let repost = try #require(
      HomeNoteCardContent.card(of: Self.post(.repost, .notFound, body: Self.note("the body's copy")), display: display))
    #expect(repost.text == nil && repost.status.text == "Note not found")
    #expect(repost.title == HomeKeyLabel.short(Self.named))
    let plain = HomePost(id: HomeFixtures.event(Self.poster, 300).id, author: Self.poster, createdAt: 300, text: "hi")
    #expect(HomeNoteCardContent.card(of: plain, display: display) == nil)
  }

  /// The load button's tap asks the row's list to load the card's note; a card without the button sends nothing.
  @Test func theLoadButtonsTapLoadsTheNote() {
    let sent = SentActions()
    let actions = TimelineRowActions(perform: { sent.actions.append($0) }, openAuthor: { _ in })
    HomeNoteCardContent.tapLoad(Self.content(.quote, .notFound), actions: actions)
    #expect(sent.actions.isEmpty)
    HomeNoteCardContent.tapLoad(Self.content(.repost, .failed, mobileData: true), actions: actions)
    #expect(sent.actions == [.load(.note(Self.noteID))])
  }

  /// The drawn card keeps the button's slot in every state: the text, long enough to fill every line, leaves the slot
  /// blank when no button shows (so it breaks lines the same way in every state), and the button draws there when the
  /// content shows it.
  @Test func theDrawnCardKeepsTheButtonsSlotInEveryState() throws {
    let long = String(repeating: "a ", count: 400)
    let text = HomeNoteCardContent(
      card: HomeCardNote(id: Self.noteID, state: .note(Self.note(long))), namedAuthor: nil, placeholder: "Quoted note",
      mobileData: false)
    #expect(text.load == nil)
    let drawnText = try Self.ink(text)
    #expect(drawnText.slot == 0, "the text took the button's slot")
    #expect(drawnText.column > 0, "the text drew next to the slot")

    let notFound = Self.content(.quote, .notFound, mobileData: true)
    #expect(notFound.load != nil)
    #expect(try Self.ink(notFound).slot > 0, "the load button did not draw")
    #expect(try Self.ink(Self.content(.quote, .notFound)).slot == 0)
  }

  static let width: CGFloat = 320
  static let padding: CGFloat = 10

  /// The inked pixels of the card drawn at `width` (Dynamic Type large, scale 1), inside the button's slot and in the
  /// strip of the text column just left of it, both inside the padding.
  static func ink(_ content: HomeNoteCardContent) throws -> (slot: Int, column: Int) {
    let renderer = ImageRenderer(
      content: HomeNoteCard(content: content).frame(width: width).environment(\.dynamicTypeSize, .large))
    renderer.scale = 1
    let image = try #require(renderer.cgImage)
    let pixelsWide = image.width
    let pixelsHigh = image.height
    var pixels = [UInt8](repeating: 0, count: pixelsWide * pixelsHigh * 4)
    let context = try #require(
      CGContext(
        data: &pixels, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: pixelsWide * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
    // The slot's width as the card scales it (`@ScaledMetric` relative to the footnote style) at the drawn size.
    let slot = UIFontMetrics(forTextStyle: .footnote).scaledValue(
      for: TimelineLayoutPolicy.noteCardButtonSlotWidth,
      compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
    let slotStart = Int((width - padding - slot).rounded(.up)) + 1
    let slotEnd = Int(width - padding) - 1
    let rows = (Int(padding) + 1)..<(pixelsHigh - Int(padding) - 1)
    func inked(_ columns: Range<Int>) -> Int {
      var count = 0
      for row in rows {
        for column in columns where pixels[(row * pixelsWide + column) * 4 + 3] > 64 { count += 1 }
      }
      return count
    }
    return (inked(slotStart..<slotEnd), inked((slotStart - 24)..<(slotStart - 2)))
  }
}

/// The row actions a test's card sent.
@MainActor
private final class SentActions {
  var actions: [TimelineRowAction] = []
}
