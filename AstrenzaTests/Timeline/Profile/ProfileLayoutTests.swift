import CoreGraphics
import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The profile header and the end row keep their measured heights through everything that resolves (decision 0002,
/// "Profiles"; plan 4.5 a): a stored profile with a long name, a long bio and custom emoji, the follow count, the badge,
/// the banner's, the avatar's and the emoji's pictures (extreme on purpose), mobile data mode's load button, a newer
/// profile, the tab; each alone and all of them, at the widths of an iPhone SE (3rd generation) and an iPhone 17 Pro
/// and the narrowest width, from the default to the largest accessibility Dynamic Type size. Only the room the list gives
/// it (`ProfileRoom`) and the user's "more" and "less" change the header's height, and an open bio keeps its height whatever
/// newer profile arrives. The rows of a profile list are the home rows: they are checked here at the accessibility sizes
/// the home tests leave out.
@MainActor @Suite(.serialized)
struct ProfileLayoutTests {
  nonisolated static let widths: [CGFloat] = [320, 375, 402]
  nonisolated static let sizes: [DynamicTypeSize] = [
    .large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5,
  ]
  nonisolated static let accessibilitySizes: [DynamicTypeSize] = [.accessibility1, .accessibility5]

  static let author = HomeFixtures.key(1)
  /// Followed by them, and named in their bio.
  static let reader = HomeFixtures.key(2)
  static let avatar = "https://img.example.com/profile-avatar.png"
  static let banner = "https://img.example.com/profile-banner.png"
  static let blob = "https://img.example.com/blob.png"
  static let wave = "https://img.example.com/wave.png"
  static let address = NIP05Address.valid("someone@example.com")

  static let longBio =
    (0..<12).map { "Line \($0) of a bio :blob: that goes on and on and wraps on a phone :wave:" }
    .joined(separator: "\n") + ((try? NostrURI.uri(for: .npub(reader))) ?? "")

  /// A profile with every part the header draws, extreme texts included.
  static func profile(at time: Int64 = 50, about: String = longBio) -> Event {
    let content: [String: String] = [
      "display_name": "A rather long display name :blob::wave: with :blob: emoji in it :wave:",
      "about": about, "picture": avatar, "banner": banner, "nip05": "\(address)",
      "website": "https://example.com/" + String(repeating: "page", count: 20),
      "lud16": String(repeating: "pay", count: 20) + "@example.com",
    ]
    let data = (try? JSONSerialization.data(withJSONObject: content, options: .sortedKeys)) ?? Data()
    return HomeFixtures.event(
      author, time, kind: 0, tags: [["emoji", "blob", blob], ["emoji", "wave", wave]],
      content: String(bytes: data, encoding: .utf8) ?? "")
  }

  static var contacts: Event {
    HomeFixtures.event(author, 60, kind: 3, tags: (2..<1_202).map { ["p", HomeFixtures.key($0).hex] })
  }

  /// What each resolve does to the header (the pictures are kept in the cache before they are announced).
  static let resolves = [
    "awaited", "profile", "contacts", "nip05", "unverified", "pictures", "mobile data", "tab", "newer short profile",
    "answered",
  ]

  static func resolve(_ name: String, _ row: inout ProfileHeaderRow, display: ResolverDisplay) {
    switch name {
    case "awaited", "answered": row.header.isAwaited = name == "awaited"
    case "profile": _ = row.header.ingest([profile()])
    case "contacts": _ = row.header.ingest([contacts, HomeFixtures.profile(reader, 1, name: "Bo")])
    case "nip05": _ = row.header.apply([.nip05(author, address, .verified)])
    case "unverified": _ = row.header.apply([.nip05(author, address, .notVerified)])
    case "pictures":
      display.images = pictures()
      _ = row.header.apply([
        .image(banner, ProfileHeader.bannerUse), .image(avatar, .avatar), .image(blob, .emoji), .image(wave, .emoji),
      ])
    case "mobile data": display.mobileData = true
    case "tab": row.tab = row.tab == .posts ? .replies : .posts
    case "newer short profile": _ = row.header.ingest([profile(at: 70, about: "short")])
    default: Issue.record("no resolve \(name)")
    }
  }

  /// Every picture of the header, tall, wide and tiny.
  static func pictures() -> ImageCache {
    let cache = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
    cache.keep(HomeResolverLayoutTests.picture(width: 40, height: 2000), for: avatar, .avatar)
    cache.keep(HomeResolverLayoutTests.picture(width: 4000, height: 10), for: banner, ProfileHeader.bannerUse)
    cache.keep(HomeResolverLayoutTests.picture(width: 3000, height: 20), for: blob, .emoji)
    cache.keep(HomeResolverLayoutTests.picture(width: 2, height: 2), for: wave, .emoji)
    return cache
  }

  static func height(_ content: TimelineRowContent, width: CGFloat, size: DynamicTypeSize) -> CGFloat {
    let cache = RowHeightCache(key: .init(dynamicTypeSize: size, width: width), scale: 3)
    return cache.measure(TimelineRowModel(id: ProfileListState.headerRowID, content: content))
  }

  static func height(_ row: ProfileHeaderRow, width: CGFloat, size: DynamicTypeSize) -> CGFloat {
    height(.profileHeader(row), width: width, size: size)
  }

  @Test(arguments: sizes, widths)
  func everyResolveKeepsTheHeadersHeight(size: DynamicTypeSize, width: CGFloat) {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    // Each resolve alone and all of them in order, from the header as first shown: no profile stored yet, or one
    // stored before the list showed (the badge and the pictures fill a stored profile's boxes). The room stays as it was
    // then: whether another one may come is the list's to say (`ProfileRoomTests`).
    for stored in [false, true] {
      for applied in Self.resolves.map({ [$0] }) + [Self.resolves] {
        display.images = nil
        display.mobileData = false
        var header = ProfileHeader(author: Self.author, reader: Self.reader)
        header.isAwaited = true
        if stored { _ = header.ingest([Self.profile()]) }
        var row = ProfileHeaderRow(header: header, tab: .posts)
        let before = Self.height(row, width: width, size: size)
        for name in applied { Self.resolve(name, &row, display: display) }
        let after = Self.height(row, width: width, size: size)
        #expect(
          after == before,
          "stored \(stored), \(applied.joined(separator: "+")), width \(width), \(size): \(before) -> \(after) pt")
      }
    }
  }

  /// A header is as high as what is known of the person, and a bio or an address nobody wrote leaves no gap. What is kept
  /// for somebody this phone has never seen is enough for the longest bio.
  @Test(arguments: sizes)
  func aHeaderHasRoomForWhatThereIs(size: DynamicTypeSize) {
    func height(_ content: String?) -> CGFloat {
      var header = ProfileHeader(author: Self.author, reader: Self.reader)
      header.isAwaited = true
      if let content { _ = header.ingest([HomeFixtures.event(Self.author, 50, kind: 0, content: content)]) }
      return Self.height(ProfileHeaderRow(header: header, tab: .posts), width: 375, size: size)
    }
    let long = String(repeating: "word ", count: 200)
    let (none, kept) = (height(#"{"name":"someone"}"#), height(nil))
    let (short, whole) = (height(#"{"about":"short"}"#), height(#"{"about":"\#(long)"}"#))
    let (fact, facts) = (
      height(#"{"website":"https://example.com"}"#),
      height(#"{"website":"https://example.com","lud16":"someone@example.com"}"#)
    )
    #expect(none < short && short < whole && whole <= kept, "\(size): \([none, short, whole, kept])")
    #expect(none < fact && (size.isAccessibilitySize ? fact < facts : fact == facts), "\(size): \([none, fact, facts])")
    #expect(height(#"{"about":" \n "}"#) == none)
  }

  /// The name the user gives somebody brings a line under it, at once and whatever comes of their profile.
  @Test(arguments: sizes)
  func aNameOfOnesOwnIsOneLineMore(size: DynamicTypeSize) {
    var petnames = Petnames()
    petnames.give("Captain of the harbour", to: Self.author)
    var row = ProfileHeaderRow(header: ProfileHeader(author: Self.author, reader: Self.reader), tab: .posts)
    row.header.isAwaited = true
    let before = Self.height(row, width: 375, size: size)
    _ = row.header.name(petnames)
    let named = Self.height(row, width: 375, size: size)
    #expect(named > before)
    _ = row.header.ingest([Self.profile()])
    #expect(Self.height(row, width: 375, size: size) == named)
    row.header.isAwaited = false
    #expect(Self.height(row, width: 375, size: size) == named)
    _ = row.header.name(.none)
    #expect(Self.height(row, width: 375, size: size) == before)
  }

  /// "more" opens the whole bio (taller); a newer profile while it is open changes nothing; "less" restores the
  /// height the header had.
  @Test(arguments: sizes, widths)
  func onlyMoreAndLessChangeTheHeadersHeight(size: DynamicTypeSize, width: CGFloat) {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    display.images = nil
    display.mobileData = false
    var header = ProfileHeader(author: Self.author, reader: Self.reader)
    _ = header.ingest([Self.profile()])
    var row = ProfileHeaderRow(header: header, tab: .posts)
    let closed = Self.height(row, width: width, size: size)
    row.header.expanded = true
    row.openedBio = row.header.bio
    let open = Self.height(row, width: width, size: size)
    #expect(open > closed, "width \(width), \(size): the whole bio is no taller than four lines")
    _ = row.header.ingest([Self.profile(at: 70, about: "short")])
    #expect(Self.height(row, width: width, size: size) == open, "width \(width), \(size): the open bio changed height")
    row.header.expanded = false
    row.openedBio = nil
    #expect(Self.height(row, width: width, size: size) == closed, "width \(width), \(size): less did not close it")
  }

  @Test(arguments: sizes, widths)
  func theEndRowKeepsItsHeightInEveryState(size: DynamicTypeSize, width: CGFloat) {
    let states: [TimelineEnd] = [
      .loading, .loadingPartly, .more,
      .failed(String(repeating: "A reason long enough to wrap twice on a phone ", count: 4)),
      .exhausted, .quiet(downTo: 1_700_000_000, partly: true),
    ]
    // With the room below it too, and with the flag that stands there when nothing older was found.
    let cache = RowHeightCache(key: .init(dynamicTypeSize: size, width: width), scale: 3)
    for hasRoom in [false, true] {
      let heights = states.map {
        cache.measure(TimelineRowModel(id: ProfileListState.headerRowID, content: .end($0), hasRoomBelow: hasRoom))
      }
      #expect(Set(heights).count == 1, "width \(width), \(size): \(zip(states, heights).map { "\($0) \($1)" })")
    }
  }

  /// The home rows' resolver, link card and load-button cases at the accessibility sizes.
  @Test(arguments: accessibilitySizes, widths)
  func theRowsKeepTheirHeightsAtTheAccessibilitySizes(size: DynamicTypeSize, width: CGFloat) throws {
    let rows = HomeResolverLayoutTests()
    try rows.everyResolverKeepsTheRowsHeightOrDeclaresTheChange(size: size, width: width)
    try rows.aLearnedPictureSizeIsADeclaredChangeUnlessThePageStatedIt(size: size, width: width)
    try rows.theLoadButtonsOfMobileDataModeKeepTheRowsHeight(size: size, width: width)
  }
}
