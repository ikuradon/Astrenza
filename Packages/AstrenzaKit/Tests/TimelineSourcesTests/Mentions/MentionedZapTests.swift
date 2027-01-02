import HomeTimeline
import NostrCrypto
import NostrKit
import NostrTestSupport
import StoreCore
import Testing
import ZapCore

@testable import TimelineSources

/// Received zaps in Mentions (docs/spec.md, "Zaps"): who sent them, how much, the words and the post.
@MainActor @Suite(.hangCap)
struct MentionedZapTests {
  private static let server = TestSigner(label: "zap-provider")
  private static let me = MentionsTests.me
  private let receiver: ZapReceiver

  init() throws {
    receiver = ZapReceiver(
      Self.me.publicKey, address: try #require(LightningAddress("me@example.com")),
      receiptKey: Self.server.publicKey)
  }

  private func zap(
    _ second: Int64, by sender: TestSigner, _ satoshis: Int64 = 21, _ comment: String = "", for post: Event? = nil,
    signedBy provider: TestSigner = server
  ) throws -> Event {
    try ZapReceipt.madeUp(
      satoshis: satoshis, comment: comment, for: post, to: receiver, at: second,
      sender: { try sender.accountKey.sign($0) },
      provider: { try provider.accountKey.sign($0) })
  }

  private func feed(_ events: [Event], mutes: MuteRules = .none, zaps: ZapReceiver?) -> MentionsFeed {
    MentionsFeed(store: MentionsTests.Store(events), account: Self.me.publicKey, mutes: mutes, zaps: zaps)
  }

  /// The row is the sender's, not the server's that wrote the receipt.
  @Test func showsWhoSentHowMuchWithWhichWordsForWhat() async throws {
    let mine = MentionsTests.note(100, by: Self.me)
    let profile = MentionsTests.alice.sign(createdAt: 10, kind: 0, content: #"{"name":"Alice"}"#)
    let forPost = try zap(300, by: MentionsTests.alice, 1_000, "well\nsaid", for: mine)
    let forMe = try zap(200, by: MentionsTests.bob)
    let feed = feed([mine, profile, forPost, forMe], zaps: receiver)
    let source = MentionsTests.source(try await feed.page(below: nil))
    #expect(source.rowIDs == MentionsTests.ids([forPost, forMe]) + [HomeTimelineSource.gapRowID])
    let rows = [forPost, forMe].map { source.post(HomeTimelineSource.rowID($0.id)) }
    #expect(rows[0]?.activity == .zap(satoshis: 1_000, comment: "well said"))
    #expect(rows[0]?.profile?.name == "Alice" && rows[0]?.card?.post?.text == "note 100")
    #expect(rows[1]?.activity == .zap(satoshis: 21, comment: nil))
    #expect(rows[1]?.author == MentionsTests.bob.publicKey && rows[1]?.card == nil)
    #expect(try await feed.newCount(after: .above(second: 0), now: 1_000, cap: 100) == 2)
  }

  /// Anybody can write a receipt. It is news only when the server behind the account's own address signed it.
  @Test func listsOnlyReceiptsThatCount() async throws {
    let forged = try zap(200, by: MentionsTests.alice, signedBy: MentionsTests.alice)
    let own = try zap(210, by: Self.me)
    let real = try zap(220, by: MentionsTests.alice)
    let feed = feed([forged, own, real], zaps: receiver)
    #expect(try await feed.page(below: nil).events == [real])
    #expect(try await feed.judged([forged, own, real]).events == [real])
    // Until the server's key is known nothing can be checked, so nothing shows.
    await feed.setZaps(nil)
    #expect(try await feed.page(below: nil).events.isEmpty)
    await feed.setZaps(receiver)
    #expect(try await feed.page(below: nil).events == [real])
  }

  /// A server may write several receipts for one payment. They are one row and one piece of news, whichever came first,
  /// and after a launch it is the one that was there before.
  @Test func onePaymentIsOneZapHoweverManyReceiptsTellOfIt() async throws {
    let first = try zap(200, by: MentionsTests.alice)
    let second = Self.server.sign(createdAt: 230, kind: ZapReceipt.kind, tags: first.tags, content: "")
    let other = try zap(220, by: MentionsTests.bob)
    let start = MentionsSeen.above(second: 0)
    let all = feed([first, second, other], zaps: receiver)
    #expect(try await all.newCount(after: start, now: 1_000, cap: 100) == 2)
    #expect(try await all.page(below: nil).events == [other, first])
    #expect(try await all.judged([second]).events.isEmpty)
    let relaunched = feed([first, second, other], zaps: receiver)
    #expect(try await relaunched.newCount(after: MentionsSeen(TimelineCursor(other)), now: 1_000, cap: 100) == 0)

    // The older one comes late: the row that is there stays.
    let late = MentionsTests.Store([second])
    let feed = MentionsFeed(store: late, account: Self.me.publicKey, zaps: receiver)
    #expect(try await feed.page(below: nil).events == [second])
    late.add([first])
    #expect(try await feed.judged([first]).events.isEmpty)
    #expect(try await feed.newCount(after: start, now: 1_000, cap: 100) == 1)
  }

  @Test func aMutedPersonOrWordHidesAZap() async throws {
    let rules = MentionsTests.rules(
      MuteItem(kind: .person, value: MentionsTests.bob.publicKey.hex), MuteItem(kind: .word, value: "spoiler"))
    let shown = try zap(230, by: MentionsTests.alice, 21, "thanks")
    let events = [try zap(210, by: MentionsTests.bob), try zap(220, by: MentionsTests.alice, 21, "a spoiler"), shown]
    let feed = feed(events, mutes: rules, zaps: receiver)
    let source = MentionsTests.source(try await feed.page(below: nil))
    #expect(source.rowIDs == MentionsTests.ids([shown]) + [HomeTimelineSource.gapRowID])
    #expect(try await feed.newCount(after: .above(second: 0), now: 1_000, cap: 100) == 1)
  }

  /// The account took another address, or none: what the server of the old one signed goes from the list as a deleted
  /// post does, and comes back with the address.
  @Test func aZapThatCountsNoMoreLeavesTheList() async throws {
    let (zap, mention) = (
      try zap(200, by: MentionsTests.alice), MentionsTests.note(100, by: MentionsTests.bob, to: [Self.me])
    )
    let feed = feed([zap, mention], zaps: receiver)
    let source = MentionsTests.source(try await feed.page(below: nil))
    #expect(source.rowIDs == MentionsTests.ids([zap, mention]) + [HomeTimelineSource.gapRowID])
    #expect(try await feed.zapsGone(among: source.materializer.entriesRead).isEmpty)
    await feed.setZaps(nil)
    let gone = try await feed.zapsGone(among: source.materializer.entriesRead)
    #expect(gone == [zap.id])
    source.withdraw(gone)
    source.tick(now: 2)
    #expect(source.rowIDs == MentionsTests.ids([mention]) + [HomeTimelineSource.gapRowID])

    await feed.setZaps(receiver)
    let page = try await feed.page(below: nil)
    source.receive(page.events, context: page.context, muted: page.muted)
    source.refresh()
    source.tick(now: 3)
    #expect(source.rowIDs == MentionsTests.ids([zap, mention]) + [HomeTimelineSource.gapRowID])
  }
}
