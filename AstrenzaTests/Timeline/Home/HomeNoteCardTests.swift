import HomeTimeline
import NostrKit
import SwiftUI
import Testing
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// What the card of a quoted or reposted note draws (decision 0002, "Resolvers"): every state's line for a quote and a
/// repost, read from the card's state, mobile data mode's load button, and the drawn card with its button slot
/// reserved in every state. The card's height in every state is `HomeResolverLayoutTests`'.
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

  @Test(arguments: Kind.allCases)
  func everyStateDrawsItsLine(kind: Kind) {
    let placeholder = kind == .quote ? "Quoted note" : "Reposted note"
    let loading = Self.content(kind, .loading)
    #expect(loading.title == (kind == .quote ? nil : HomeKeyLabel.short(Self.named)))
    #expect(loading.text == nil && loading.status.text == placeholder && loading.load == nil)

    let shown = Self.content(kind, .note(Self.note()))
    #expect(shown.title == "Carol" && shown.text == "the note" && shown.load == nil)
    #expect(Self.content(kind, .note(Self.note(name: nil))).title == HomeKeyLabel.short(Self.author))

    let ends: [(HomeCardNote.State, String)] = [
      (.note(.deleted(by: Self.author)), "Deleted note"),
      (.note(Self.note(warning: "spoiler")), "Content warning: spoiler"),
      (.note(Self.note(warning: "")), "Content warning"),
      (.note(Self.note(kind: 30_023)), "Unsupported note (kind 30023)"),
      (.notFound, "Note not found"),
      (.failed, "Couldn't load note"),
    ]
    for (state, line) in ends {
      let content = Self.content(kind, state)
      #expect(content.text == nil, "\(line)")
      #expect(content.status.text == line)
      #expect(content.load == nil, "no button outside mobile data mode: \(line)")
    }
  }

  /// R7: in mobile data mode a card left not found or failed shows the load button for its note; no other state does.
  @Test(arguments: Kind.allCases)
  func theLoadButtonShowsOnlyForANoteLeftNotFoundOrFailedInMobileData(kind: Kind) {
    #expect(Self.content(kind, .notFound, mobileData: true).load == Self.noteID)
    #expect(Self.content(kind, .failed, mobileData: true).load == Self.noteID)
    for state: HomeCardNote.State in [.loading, .note(Self.note()), .note(.deleted(by: Self.author))] {
      #expect(Self.content(kind, state, mobileData: true).load == nil)
    }
  }

  /// A repost's card draws its card's state, never its body's note (which only a kind 1 target carries).
  @Test func aRepostsCardDrawsTheCardNeverTheBody() {
    let bodyNote = Self.note("the body's copy")
    let notFound = HomeNoteCardContent.repost(
      Self.post(.repost, .notFound, body: bodyNote), targetAuthor: Self.named, mobileData: false)
    #expect(notFound.text == nil && notFound.status.text == "Note not found")
    let unsupported = HomeNoteCardContent.repost(
      Self.post(.repost, .note(Self.note(kind: 30_023))), targetAuthor: Self.named, mobileData: false)
    #expect(unsupported.status.text == "Unsupported note (kind 30023)")
    let shown = HomeNoteCardContent.repost(
      Self.post(.repost, .note(Self.note("the card's note"))), targetAuthor: Self.named, mobileData: false)
    #expect(shown.text == "the card's note")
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
