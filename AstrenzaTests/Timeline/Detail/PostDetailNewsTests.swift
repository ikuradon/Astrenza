import DebugTimelineWorld
import Foundation
import NostrKit
import Testing
import ZapCore

@testable import Astrenza
@testable import TimelineSources

/// What the clock asks the relays for while a post is open.
@MainActor @Suite(.hangCap)
struct PostDetailNewsTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "post-news-alice")
  let bob = TestSigner(label: "post-news-bob")

  private func session(_ store: RecordingStore) async throws -> (AccountSession, FakeSync) {
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    return (session, sync)
  }

  private func reply(_ second: Int64, to post: Event) -> Event {
    bob.sign(createdAt: second, kind: 1, tags: [["e", post.id.hex, "", "root"]], content: "reply \(second)")
  }

  /// While the screen is open the relays are asked for new replies again and again, and no longer once it is left.
  @Test func newRepliesShowWhileTheScreenIsOpen() async throws {
    let opened = alice.sign(createdAt: 100, kind: 1, content: "a post")
    let (session, sync) = try await session(RecordingStore([opened]))
    await sync.setRelayPosts([])
    let model = PostDetailModel(session: session, post: opened.id)
    model.newsInterval = .milliseconds(50)
    let run = Task { await model.run() }
    defer { run.cancel() }
    model.appeared()
    await eventually { model.rows.status == .complete }
    // Relays are asked for what is new only.
    let answer = reply(Int64(Date.now.timeIntervalSince1970), to: opened)
    await sync.setRelayPosts([answer, reply(200, to: opened)])
    await eventually { model.source.thread?.replies.map(\.id) == [answer.id] }
    #expect(model.rows.status == .complete, "the screen says that it looks for replies")
    model.disappeared()
    // What was asked already ends.
    try await Task.sleep(for: .milliseconds(500))
    let asked = await sync.postQueries.count
    try await Task.sleep(for: .milliseconds(1_500))
    #expect(await sync.postQueries.count == asked)
  }

  /// In Low Power Mode the clock asks nothing. It goes on as soon as the mode is off.
  @Test func inLowPowerModeAnOpenPostAsksNothingByItself() async throws {
    let opened = alice.sign(createdAt: 100, kind: 1, content: "a post")
    let (session, sync) = try await session(RecordingStore([opened]))
    await sync.setRelayPosts([])
    let model = PostDetailModel(session: session, post: opened.id)
    var isOn = true
    model.lowPower = LowPower { isOn }
    model.newsInterval = .milliseconds(50)
    let run = Task { await model.run() }
    defer { run.cancel() }
    model.appeared()
    defer { model.disappeared() }
    await eventually { model.rows.status == .complete }
    let asked = await sync.postQueries.count
    try await Task.sleep(for: .milliseconds(1_500))
    #expect(await sync.postQueries.count == asked)
    isOn = false
    model.lowPower.look()
    await eventually { await sync.postQueries.count > asked }
  }

  /// Mentions or another screen brings a receipt for the post while it is open: the sum grows without a pull.
  @Test func aZapThatComesWhileThePostIsOpenIsCounted() async throws {
    let opened = alice.sign(createdAt: 100, kind: 1, content: "a zapped post")
    let profile = alice.sign(createdAt: 99, kind: 0, content: #"{"lud16":"alice@example.com"}"#)
    let receiver = ZapReceiver(
      alice.publicKey, address: try #require(LightningAddress("alice@example.com")),
      receiptKey: FixtureZapServers.key.publicKey)
    func receipt(_ satoshis: Int64, at time: Int64) throws -> Event {
      try ZapReceipt.madeUp(
        satoshis: satoshis, for: opened, to: receiver, at: time, sender: bob.accountKey.sign,
        provider: FixtureZapServers.key.sign)
    }
    let store = RecordingStore([opened, profile, try receipt(21, at: 200)])
    let (session, sync) = try await session(store)
    let model = PostDetailModel(session: session, post: opened.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.zaps?.satoshis == 21 && model.source.reactions.zapsAsked != .running }
    let new = try receipt(100, at: 300)
    store.add([new])
    await sync.store([new])
    await eventually { model.zaps?.satoshis == 121 }
    #expect(model.source.reactions.zaps.first?.satoshis == 121)
  }
}
