import CoreGraphics
import HomeTimeline
import NostrKit
import Testing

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
    func signingAccounts(besides account: PublicKey) -> [AccountListEntry] { accounts }
    func carryOut(_ tap: OtherAccountTap, as account: PublicKey, for shown: AccountWriter) { taps.append(tap) }
  }

  private func menu(_ post: HomePost, others: Others? = nil, opens: Bool = true) -> PostMenu {
    let account = HomeFixtures.key(9)
    let writer = AccountWriter(account: account, activity: OwnActivityModel(account: account), backend: backend)
    writer.others = others
    guard opens else { return PostMenu(post: post, writer: writer, open: nil) }
    return PostMenu(post: post, writer: writer, open: { _ in })
  }

  private func post(by author: PublicKey, _ content: String = "hello there", zaps: Bool = false) throws -> HomePost {
    var post = try #require(HomePost(event: HomeFixtures.event(author, 100, content: content)))
    post.profile = HomeProfile(name: "Alice", picture: nil, takesZaps: zaps)
    return post
  }

  private func titles(_ groups: [[PostMenuItem]]?) -> [[String]]? { groups.map { $0.map { $0.map(\.title) } } }

  /// The same menu on every post; only who wrote it decides what ends it.
  @Test func theMenuButtonOffersTheSameOnEveryPost() throws {
    let theirs = titles(menu(try post(by: alice)).more)
    let own = titles(menu(try post(by: HomeFixtures.key(9))).more)
    #expect(theirs == [["Relays"], ["Copy address", "Open in browser"], ["View details"], ["Mute @Alice"]])
    #expect(own == [["Relays"], ["Copy address", "Open in browser"], ["View details"], ["Delete post"]])
    #expect(titles(menu(try post(by: alice), opens: false).more)?.contains(["View details"]) == false)
  }

  @Test func aLongPressOnAButtonOffersOnlyWhatWorks() throws {
    let post = try post(by: alice)
    // One account, a post that is open already, and somebody who cannot be zapped.
    #expect(menu(post, opens: false).groups(at: .reply) == nil && menu(post).groups(at: .zap) == nil)
    #expect(titles(menu(post).groups(at: .reply)) == [["Open conversation"]])
    #expect(titles(menu(post).groups(at: .repost)) == [["Quote", "Repost"]])
    let amounts = menu(try self.post(by: alice, zaps: true)).groups(at: .zap)
    #expect(titles(amounts)?.first?.first == "21 sats")
    #expect(amounts?.first?.count == ZapModel.amounts.count)
    let others = Others()
    others.accounts = [AccountListEntry(account: HomeFixtures.key(8), name: "Bob", canWrite: true)]
    #expect(
      titles(menu(post, others: others).groups(at: .react)) == [["React from Bob"], ["React", "Choose an emoji"]])
    let reply = try #require(menu(post, others: others).groups(at: .reply))
    #expect(titles(reply) == [["Reply from Bob"], ["Open conversation"]])
    reply.first?.first?.perform()
    #expect(others.taps == [.reply(to: post.id)])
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
