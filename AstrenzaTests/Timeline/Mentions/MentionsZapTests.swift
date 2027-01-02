import HomeTimeline
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing
import ZapCore

@testable import Astrenza
@testable import TimelineSources

/// The zaps an account got, in Mentions (docs/spec.md, "Zaps").
@MainActor @Suite(.hangCap)
struct MentionsZapTests {
  typealias World = MentionsHarness

  /// A zap is listed once the server of the account's address said which key signs its receipts, and one that another key
  /// signed never is. The key is kept: the next launch lists the zap before any server answers.
  @Test func aZapIsListedWhenItsReceiptCounts() async throws {
    let world = try World()
    let profile = world.me.sign(createdAt: 100, kind: 0, content: #"{"lud16":"me@example.com"}"#)
    let receiver = ZapReceiver(
      world.me.publicKey, address: try #require(LightningAddress("me@example.com")),
      receiptKey: FixtureZapServers.key.publicKey)
    func receipt(_ satoshis: Int64, at time: Int64, by key: SecretKey) throws -> Event {
      try ZapReceipt.madeUp(
        satoshis: satoshis, to: receiver, at: time, sender: world.alice.accountKey.sign, provider: key.sign)
    }
    let zap = try receipt(21, at: World.ago(60), by: FixtureZapServers.key)
    let forged = try receipt(5_000, at: World.ago(50), by: world.bob.accountKey)
    world.store.add([profile])
    let (model, sync) = try await world.launch()
    await World.holds([zap, forged], sync)
    let task = await world.running(model, sync)
    await eventually { world.rows(model) == [zap.createdAt] }
    let row = try #require(model.source?.rowIDs.first)
    #expect(model.source?.post(row)?.author == world.alice.publicKey)
    task.cancel()

    world.backend.fixtureZaps.servers.fail(with: .unreachable)
    let next = MentionsTimelineModel(session: world.session, clock: { World.ago(0) })
    let second = Task { await next.run() }
    defer { second.cancel() }
    await eventually { next.source != nil }
    #expect(world.rows(next) == [zap.createdAt])
  }

  /// The account gave up its address on another device. What came to it is no zap any more, in the list and in the badge
  /// alike, and nothing else goes.
  @Test func aZapLeavesWithTheAddressItCameTo() async throws {
    let world = try World()
    let profile = world.me.sign(createdAt: 100, kind: 0, content: #"{"lud16":"me@example.com"}"#)
    let receiver = ZapReceiver(
      world.me.publicKey, address: try #require(LightningAddress("me@example.com")),
      receiptKey: FixtureZapServers.key.publicKey)
    let zap = try ZapReceipt.madeUp(
      satoshis: 21, to: receiver, at: World.ago(60), sender: world.alice.accountKey.sign,
      provider: FixtureZapServers.key.sign)
    let mention = World.mention(World.ago(90), by: world.bob, of: world.me)
    world.store.add([profile, zap, mention])
    let (model, sync) = try await world.launch()
    let task = await world.running(model, sync)
    defer { task.cancel() }
    await eventually { world.rows(model) == [zap.createdAt, mention.createdAt] }
    let without = world.me.sign(createdAt: World.ago(10), kind: 0, content: #"{"name":"me"}"#)
    world.store.add([without])
    await sync.store([without])
    await eventually { world.rows(model) == [mention.createdAt] }
  }

  /// The address is back, and with it the zaps that came to it, also one far below the newest hundred entries.
  @Test func olderZapsComeBackWithTheirAddress() async throws {
    let world = try World()
    func profile(_ content: String, at time: Int64) -> Event {
      world.me.sign(createdAt: time, kind: 0, content: content)
    }
    let receiver = ZapReceiver(
      world.me.publicKey, address: try #require(LightningAddress("me@example.com")),
      receiptKey: FixtureZapServers.key.publicKey)
    let zap = try ZapReceipt.madeUp(
      satoshis: 21, to: receiver, at: World.ago(2_000), sender: world.alice.accountKey.sign,
      provider: FixtureZapServers.key.sign)
    let mentions = (1...120).map { World.mention(World.ago(Int64($0) * 10), by: world.bob, of: world.me) }
    let oldest = World.mention(World.ago(3_000), by: world.bob, of: world.me)
    let all = (mentions + [zap, oldest]).map(\.createdAt)
    world.store.add([profile(#"{"lud16":"me@example.com"}"#, at: 100), zap, oldest] + mentions)
    let (model, sync) = try await world.launch()
    let task = await world.running(model, sync)
    defer { task.cancel() }
    await world.loadOlder(model)
    await eventually { world.rows(model) == all }
    let gone = profile(#"{"name":"me"}"#, at: World.ago(10))
    world.store.add([gone])
    await sync.store([gone])
    await eventually { !world.rows(model).contains(zap.createdAt) }

    let back = profile(#"{"lud16":"me@example.com"}"#, at: World.ago(9))
    world.store.add([back])
    await sync.store([back])
    await eventually { model.source?.materializer.entriesRead.contains(zap.id) == true }
    model.source?.showWaitingRows()
    await eventually { world.rows(model) == all }
  }

  /// VoiceOver calls a post the account's own only once it is known to be.
  @Test func aZapForSomebodyElsesPostIsNotCalledTheAccounts() throws {
    let world = try World()
    let receiver = ZapReceiver(
      world.me.publicKey, address: try #require(LightningAddress("me@example.com")),
      receiptKey: FixtureZapServers.key.publicKey)
    func spoken(_ post: Event?, isStored: Bool = true) throws -> String {
      let receipt = try ZapReceipt.madeUp(
        satoshis: 21, for: post, to: receiver, at: 200, sender: world.alice.accountKey.sign,
        provider: FixtureZapServers.key.sign)
      var row = try #require(HomePost(event: receipt, showsActivity: true))
      if isStored { row.card?.post = post.flatMap(HomePost.init(event:)) }
      return HomeActivityRow.spoken(row, try #require(row.activity))
    }
    let mine = world.me.sign(createdAt: 100, kind: 1, content: "mine")
    let theirs = world.bob.sign(createdAt: 100, kind: 1, content: "theirs")
    #expect(try spoken(mine).hasSuffix("zapped your post with 21 sats"))
    #expect(try spoken(theirs).hasSuffix("zapped you 21 sats for a post"))
    #expect(try spoken(mine, isStored: false).hasSuffix("zapped you 21 sats for a post"))
    #expect(try spoken(nil).hasSuffix("zapped you 21 sats"))
  }
}
