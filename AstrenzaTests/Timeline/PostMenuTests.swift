import CoreGraphics
import HomeTimeline
import NostrKit
import Store
import SwiftUI
import Testing
import TimelineRows
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The menus of a post and of the buttons under it (docs/spec.md, "A post in a list" and W10).
@MainActor
struct PostMenuTests {
  private let alice = HomeFixtures.key(1)
  private let backend = FakeBackend()

  private final class Others: OtherAccounts {
    var accounts: [AccountListEntry] = []
    var taps: [OtherAccountTap] = []
    let pictures = AccountPictures()
    var signingAccounts: [AccountListEntry] { accounts }
    func carryOut(_ tap: OtherAccountTap, as account: PublicKey, for shown: AccountWriter) { taps.append(tap) }
    func borrow(_ account: PublicKey, for place: DraftPlace, of home: AccountWriter) async -> BorrowedWriter? { nil }
  }

  private final class Lists { var opened: [(list: PostList, post: EventID)] = [] }
  private let lists = Lists()

  private func menu(_ post: HomePost, others: Others? = nil, opens: Bool = true) -> PostMenu {
    let account = HomeFixtures.key(9)
    let writer = AccountWriter(account: account, activity: OwnActivityModel(account: account), backend: backend)
    writer.others = others
    writer.openList = { [lists] list, post in lists.opened.append((list, post)) }
    guard opens else { return PostMenu(post: post, writer: writer, open: nil) }
    return PostMenu(post: post, writer: writer, open: { _ in })
  }

  private func post(by author: PublicKey, _ content: String = "hello there", zaps: Bool = false) throws -> HomePost {
    var post = try #require(HomePost(event: HomeFixtures.event(author, 100, content: content)))
    post.profile = HomeProfile(name: "Alice", picture: nil, takesZaps: zaps)
    return post
  }

  private func titles(_ groups: [[PostMenuItem]]?) -> [[String]]? { groups.map { $0.map { $0.map(\.title) } } }

  /// The same menu on every post; only who wrote it decides what begins and ends it.
  @Test func theMenuButtonOffersTheSameOnEveryPost() throws {
    let theirs = titles(menu(try post(by: alice)).more)
    let own = titles(menu(try post(by: HomeFixtures.key(9))).more)
    let views = ["View quotes", "View reposts", "View reactions"]
    let both = [
      ["Relays"], ["Bookmark", "Pin to your profile"], ["Copy address", "Open in browser"], views + ["View details"],
    ]
    #expect(theirs == [["Hide post"]] + both + [["Mute @Alice"]])
    #expect(own == both + [["Delete post"]])
    #expect(titles(menu(try post(by: alice), opens: false).more)?.contains(views) == true)
    let times = try #require(menu(try post(by: alice)).more.last?.first)
    #expect(
      times.children.map(\.title) == ["For 6 hours", "For 1 day", "For 1 week", "For 1 month", "For good"])
    let zapped = menu(try post(by: alice, zaps: true))
    #expect(titles(zapped.more)?.contains(views + ["View zaps", "View details"]) == true)
  }

  /// A mute is never for a planet: two people can have the name of one.
  @Test func whoIsMutedIsNamedUnderAMaskToo() throws {
    var (post, names) = (try post(by: alice), Petnames.none)
    names.mask = PeopleMask()
    post.profile = names.profile(post.profile, of: alice)
    #expect(post.profile?.name != "Alice")
    #expect(titles(menu(post).more)?.last == ["Mute @Alice"])
  }

  /// The lists stand on the buttons they belong to, and in every menu nothing that opens none.
  @Test func theListsOfAPostStandOnItsButtons() throws {
    let post = try post(by: alice, zaps: true)
    let menu = menu(post)
    let entries = [PostBarPlace.repost, .react, .zap].compactMap { menu.groups(at: $0)?.first }
    #expect(titles(entries) == [["View quotes", "View reposts"], ["View reactions"], ["View zaps"]])
    for entry in entries.joined() { entry.perform() }
    #expect(lists.opened.map(\.list) == PostList.allCases && lists.opened.allSatisfy { $0.post == post.id })
    menu.writer.openList = nil
    #expect((menu.whole + menu.more).joined().allSatisfy { !$0.title.hasPrefix("View ") || $0.title == "View details" })
  }

  /// It says why, in the menus and after a swipe, and never asks first.
  @Test func aProtectedPostIsNotReposted() async throws {
    let event = HomeFixtures.event(alice, 100, tags: [["-"]], content: "protected")
    let post = try #require(HomePost(event: event))
    let others = Others()
    others.accounts = [AccountListEntry(account: HomeFixtures.key(8), name: "Bob", canWrite: true)]
    let menu = menu(post, others: others)
    let entries = try #require(menu.groups(at: .repost)).joined()
    let refused = entries.filter { $0.refusal != nil }.map(\.title)
    #expect(refused == ["Repost from Bob", "Repost"])
    #expect(menu.whole.joined().filter { $0.refusal != nil }.map(\.title) == ["Repost"])
    let writer = try await ComposerModelTests().writer()
    PostMenu(post: post, writer: writer, open: nil).perform(.repost)
    #expect(writer.reposting == nil && writer.problem == .refused(.protected))
  }

  @Test func aLongPressOnAButtonOffersOnlyWhatWorks() throws {
    let post = try post(by: alice)
    // One account, a post that is open already, and somebody who cannot be zapped.
    #expect(menu(post, opens: false).groups(at: .reply) == nil && menu(post).groups(at: .zap) == nil)
    #expect(titles(menu(post).groups(at: .reply)) == [["Open conversation"]])
    #expect(titles(menu(post).groups(at: .repost)) == [["View quotes", "View reposts"], ["Quote", "Repost"]])
    let amounts = menu(try self.post(by: alice, zaps: true)).groups(at: .zap)
    #expect(titles(amounts)?.last?.first == "21 sats")
    #expect(amounts?.last?.count == ZapModel.amounts.count)
    let others = Others()
    others.accounts = [AccountListEntry(account: HomeFixtures.key(8), name: "Bob", canWrite: true)]
    #expect(
      titles(menu(post, others: others).groups(at: .react))
        == [["View reactions"], ["React from Bob"], ["React", "Choose an emoji", "Bookmark"]])
    let reply = try #require(menu(post, others: others).groups(at: .reply))
    #expect(titles(reply) == [["Reply from Bob"], ["Open conversation"]])
    reply.first?.first?.perform()
    #expect(others.taps == [.reply(to: post.id)])
  }

  @Test func aRepostedPostCanBeRepostedAgain() throws {
    let post = try post(by: alice)
    let menu = menu(post)
    menu.writer.activity.expect(.repost, true, on: post.id)
    #expect(titles(menu.groups(at: .repost))?.last == ["Quote", "Repost again", "Undo repost"])
    #expect(titles(menu.whole)?.first?.prefix(4) == ["Reply", "Undo repost", "Repost again", "Quote"])
  }

  /// The search, the quotes and the pinned posts have no menus on the buttons.
  @Test func theOnlyMenuOfAPostHasTheOtherAccountsToo() throws {
    let post = try post(by: alice)
    #expect(titles(menu(post).alone) == titles(menu(post).whole))
    let others = Others()
    others.accounts = [AccountListEntry(account: HomeFixtures.key(8), name: "Bob", canWrite: true)]
    let groups = menu(post, others: others).alone
    #expect(titles(groups)?.filter { $0 != ["From another account"] } == titles(menu(post, others: others).whole))
    let entry = try #require(groups.joined().first { $0.title == "From another account" })
    #expect(entry.children.map(\.title) == ["Reply from Bob", "Repost from Bob", "React from Bob"])
    for child in entry.children { child.perform() }
    #expect(others.taps == [.reply(to: post.id), .repost(post.id), .react(to: post.id)])
  }

  /// VoiceOver finds no buttons under a post there: what they do, their menus too, are actions, one after another.
  @Test func withoutButtonsEverythingTheyDoIsSpoken() throws {
    let others = Others()
    others.accounts = [AccountListEntry(account: HomeFixtures.key(8), name: "Bob", canWrite: true)]
    let spoken = menu(try post(by: alice, zaps: true), others: others).spoken
    let titles = spoken.map(\.title)
    #expect(titles.prefix(6) == ["Reply", "Repost", "Quote", "React", "Choose an emoji", "Zap"])
    #expect(titles.contains("Share") && titles.contains("Relays") && titles.contains("Mute @Alice, For 1 day"))
    try #require(spoken.first { $0.title == "From another account, React from Bob" }).perform()
    #expect(others.taps.count == 1 && spoken.allSatisfy { $0.children.isEmpty })
  }

  /// A long press opens a link where a tap does not, and copies it: with several it asks which. None of a covered post.
  @Test func aLongPressOffersTheLinksOfThePost() throws {
    AppPreferences.shared = AppPreferences(store: MemoryPreferences())
    defer { AppPreferences.shared = AppPreferences(store: MemoryPreferences()) }
    let one = menu(try post(by: alice, "see https://example.com/a and https://example.com/a")).whole
    #expect(titles(one)?.contains(["Open link in browser", "Copy link"]) == true)
    #expect(one.joined().first { $0.title == "Copy link" }?.children.isEmpty == true)
    let two = menu(try post(by: alice, "https://example.com/a https://example.com/b #tag")).whole
    let links = try #require(two.first { $0.first?.title == "Open link in browser" })
    #expect(links.map { $0.children.map(\.title) } == Array(repeating: ["example.com/a", "example.com/b"], count: 2))
    AppPreferences.shared.linkPlace = .browser
    let other = menu(try post(by: alice, "see https://example.com/a")).whole
    #expect(titles(other)?.contains(["Open link in Astrenza", "Copy link"]) == true)
    var covered = try #require(
      HomePost(
        event: HomeFixtures.event(
          alice, 100, tags: [["content-warning", "spoiler"]], content: "see https://example.com/a")))
    #expect(titles(menu(covered).whole)?.joined().contains("Copy link") == false)
    covered.isRevealed = true
    #expect(titles(menu(covered).whole)?.joined().contains("Copy link") == true)
  }

  /// Only in developer mode, and then last on every post; a repost's says which row it is in.
  @Test func showEventIsTheLastEntryInDeveloperMode() throws {
    AppPreferences.shared = AppPreferences(store: MemoryPreferences())
    defer { AppPreferences.shared = AppPreferences(store: MemoryPreferences()) }
    let post = try post(by: alice)
    let before = menu(post)
    #expect((before.whole + before.more).joined().allSatisfy { $0.title != "Show event" })
    AppPreferences.shared.developerMode = true
    let repost = HomeFixtures.event(alice, 200, kind: 6).id
    var reposted = menu(post)
    reposted.row = repost
    for groups in [reposted.whole, reposted.more] { #expect(groups.last?.map(\.title) == ["Show event"]) }
    reposted.whole.last?.first?.perform()
    #expect(reposted.writer.showingEvent == .post(post.id, row: repost))
  }

  /// The event of a post its card cannot draw comes with it: nothing else says more of it than its kind.
  @Test func showEventHasWhatACardCannotDraw() throws {
    AppPreferences.shared = AppPreferences(store: MemoryPreferences())
    defer { AppPreferences.shared = AppPreferences(store: MemoryPreferences()) }
    AppPreferences.shared.developerMode = true
    let poll = HomeFixtures.event(HomeFixtures.key(2), 50, kind: 1068)
    var quoting = try #require(HomePost(event: HomeFixtures.event(alice, 100, tags: [["q", poll.id.hex]])))
    #expect(quoting.undrawn == nil)
    quoting.card?.state = .note(HomeRepostedNote(author: poll.pubkey, text: "", kind: 1068))
    let writer = menu(quoting)
    writer.whole.last?.first?.perform()
    #expect(writer.writer.showingEvent == .post(quoting.id, row: quoting.id, card: poll.id))
    PostMenu.event(poll.id, row: quoting.id, writer: writer.writer)?.first?.first?.perform()
    #expect(writer.writer.showingEvent == .post(poll.id, row: quoting.id))
  }

  /// A picture post cannot be answered yet: that is said before anybody wrote the answer, and no other account offers one.
  @Test func anAnswerToAPicturePostIsRefusedAtTheTap() throws {
    let account = FixtureData.writerKey.publicKey
    try backend.keys.save(FixtureData.writerKey, for: account)
    let writer = AccountWriter(account: account, activity: OwnActivityModel(account: account), backend: backend)
    let picture = try #require(HomePost(event: HomeFixtures.event(alice, 100, kind: 20, content: "pictures")))
    writer.answer(picture)
    #expect(writer.composing == nil && writer.problem == .refused(.unsupportedKind(20)))
    writer.answer(try post(by: alice))
    #expect(writer.composing != nil)
  }

  /// What a post cannot do is no swipe on it, and a swipe that reposts asks.
  @Test func aSwipeDoesWhatTheMenuDoes() throws {
    let post = try post(by: alice)
    #expect(!menu(post).offers(.zap) && !menu(post, opens: false).offers(.conversation))
    #expect(menu(try self.post(by: alice, zaps: true)).offers(.zap))
    // This account is read-only: it is told so and asked nothing.
    let readOnly = menu(post)
    readOnly.perform(.repost)
    #expect(readOnly.writer.reposting == nil && readOnly.writer.problem == .readOnly)
  }

  /// The buttons' places follow from the width alone, the first at the text's left edge and the last at its right one,
  /// and a touch counts for the nearest.
  @Test(arguments: [311.0, 361, 200])
  func theButtonsStandAtSixEvenPlaces(width: CGFloat) {
    let centres = PostBarPlace.allCases.map { $0.centre(in: width) }
    #expect(centres.first == 10 && centres.last == width - 10)
    for (left, right) in zip(centres, centres.dropFirst()) { #expect(abs(right - left - (width - 20) / 5) < 0.001) }
    for place in PostBarPlace.allCases {
      #expect(PostBarPlace.at(place.centre(in: width) + 5, in: width) == place)
    }
    #expect(PostBarPlace.at(-60, in: width) == nil)
  }

  /// The `@name` gives way before the name, and a letter or two of it is none. A line rounded to pixels still holds it.
  @Test(arguments: [
    (200.0, 100.0, 40.0), (143.7, 100, 40), (120, 100, 0), (148, 100, 40), (90, 90, 0),
  ])
  func theHandleGivesWayToTheName(width: CGFloat, name: CGFloat, handle: CGFloat) {
    let widths = NameAndHandleLayout.widths(in: width, name: 100, handle: 40, leastHandle: 44)
    #expect(widths.0 == name && widths.1 == handle, "\(widths)")
  }

  /// "Translate" stands only on a post in a language the user does not read.
  @Test func translateIsForOtherLanguages() throws {
    let english = try post(by: alice, "The weather is lovely today, and we are going for a long walk by the river.")
    let japanese = try post(by: alice, "今日はとてもいい天気なので、川沿いを散歩しました。")
    let number = try post(by: alice, "42")
    #expect(PostTranslation.isOffered(for: english, to: ["ja-JP"]))
    #expect(!PostTranslation.isOffered(for: english, to: ["ja-JP", "en-GB"]))
    #expect(PostTranslation.isOffered(for: japanese, to: ["en-US"]))
    #expect(!PostTranslation.isOffered(for: number, to: ["ja-JP"]))
  }
}

/// The buttons as the rows draw them.
extension PostMenuTests {
  /// Whoever wrote it, whoever reposted it, zapped or not, in a list and opened, at every text size: only the zap may
  /// be missing, and its place stays empty.
  @Test(.hangCap, arguments: [DynamicTypeSize.large, .accessibility3, .accessibility5])
  func everyPostHasItsButtonsAtTheSamePlaces(size: DynamicTypeSize) async throws {
    let (bob, me) = (HomeFixtures.key(2), HomeFixtures.key(9))
    let profiles = [alice, me].map {
      HomeFixtures.event($0, 50, kind: 0, content: #"{"name":"Somebody","lud16":"somebody@example.com"}"#)
    }
    let (hers, other, own) = (HomeFixtures.event(alice, 100), HomeFixtures.event(bob, 99), HomeFixtures.event(me, 98))
    let reposted = HomeFixtures.event(alice, 90)
    let repost = HomeFixtures.event(bob, 101, kind: 6, tags: [["e", reposted.id.hex], ["p", alice.hex]])
    var home = HomeMaterializer(authors: [alice, bob, me])
    _ = home.start([repost, hers, other, own], context: profiles + [reposted], cut: false)
    let (zapped, unknown) = (try #require(home.post(hers.id)), try #require(home.post(other.id)))
    let (mine, passedOn) = (try #require(home.post(own.id)), try #require(home.post(repost.id)))
    #expect(passedOn.repostedPost?.id == reposted.id)
    let place = PostThreadPlace(entry: PostThread.Entry(id: zapped.id), post: zapped)
    let rows: KeyValuePairs<String, TimelineRowContent> = [
      "a post": .post(zapped), "a post by nobody known": .post(unknown), "the account's own": .post(mine),
      "a repost": .post(passedOn), "the opened post": .thread(.opened(place, isReply: false, .whole)),
    ]
    let writer = menu(zapped).writer
    var first: CGRect?
    for (name, content) in rows {
      let bar = try await Self.buttons(of: content, writer: writer, size: size)
      let expected = first ?? bar.frame
      first = expected
      #expect(
        abs(bar.frame.minX - expected.minX) < 0.5 && abs(bar.frame.width - expected.width) < 0.5,
        "\(name): \(bar.frame), not \(expected)")
      let takesZaps = !["a post by nobody known", "the account's own"].contains(name)
      #expect(bar.drawn == PostBarPlace.allCases.filter { $0 != .zap || takesZaps }, "\(name)")
    }
  }

  /// Where a row has its buttons in the window, and the places where one is drawn.
  private static func buttons(
    of content: TimelineRowContent, writer: AccountWriter, size: DynamicTypeSize
  ) async throws -> (frame: CGRect, drawn: [PostBarPlace]) {
    let row = CollectionRowContent(
      row: TimelineRowModel(id: TimelineRowID("row"), content: content), dynamicTypeSize: size, activation: .none,
      writer: writer)
    let window = try HomeLatePictureTests.window(showing: UIHostingController(rootView: row))
    defer { window.isHidden = true }
    // The largest text makes a row higher than a phone.
    window.frame.size.height = 1_400
    window.layoutIfNeeded()
    await eventually { PostBarAnchorView.find(in: window).map { $0.bounds.width > 0 } == true }
    let bar = try #require(PostBarAnchorView.find(in: window))
    let pixels = try #require(HomeLatePictureTests.pixels(of: window))
    let width = Int(window.bounds.width)
    let drawn = PostBarPlace.allCases.filter { place in
      let box = bar.convert(bar.symbolFrame(of: place), to: nil)
      guard window.bounds.contains(box) else { return false }
      var (darkest, lightest) = (UInt8.max, UInt8.min)
      for y in Int(box.minY)..<Int(box.maxY) {
        for x in Int(box.minX)..<Int(box.maxX) {
          let green = pixels[(y * width + x) * 4 + 1]
          (darkest, lightest) = (min(darkest, green), max(lightest, green))
        }
      }
      return Int(lightest) - Int(darkest) > 24
    }
    return (bar.convert(bar.bounds, to: nil), drawn)
  }
}
