import NostrKit
import RelayCore
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// The outbox beside a running home sync.
extension SyncShellOutboxTests {
  /// Relay B, which Home reads, asks before it takes a reply, and the app is closed before the user answered. The next
  /// launch, with the reply due at once, asks again and sends it after the yes.
  @Test func aReplyWaitingForAnAnswerAsksAgainAfterARelaunch() async throws {
    func world(_ store: GRDBStore? = nil) throws -> SyncTestBed {
      try SyncWorld.make(configure: [Fix.relayB: { $0.authRequiredForWrites = true }], store: store)
    }
    let first = try world()
    await first.sync.setSigner(SyncShellAuthTests.Signer())
    await first.discoverAndStart()
    let list = Self.person.sign(
      createdAt: Fix.now - 50, kind: 10_002, tags: [["r", Fix.relayB.string]], content: "")
    _ = try first.store.insert([try #require(VerifiedEvent(verifying: list))], from: nil)
    let reply = Self.post(to: [Self.person])
    try await first.sync.publish(reply)
    await first.settle()
    try #require(await first.state.authQuestions.map(\.relay) == [Fix.relayB])
    await first.sync.stop()

    let second = try world(first.store)
    await second.sync.setSigner(SyncShellAuthTests.Signer())
    await second.sync.launch()
    await second.sync.startHome()
    await second.settle()
    let question = try #require(await second.state.authQuestions.first)
    await second.sync.answerAuth(question.id, .allow)
    await second.settle()
    #expect(Self.holds(Fix.relayB, reply, in: second))
  }

  /// One relay took the post and the other is away when another client's deletion of it arrives: the post does not go to
  /// the second one any more.
  @Test func aPostDeletedWithAnotherClientIsNotSentAnyMore() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3)
    bed.network.store([Self.ownList], on: Fix.bootA)
    await bed.discoverAndStart()
    bed.network.setReachable(Fix.relayA, false)
    await bed.drop(Fix.relayA)
    let post = Self.post()
    try await bed.sync.publish(post)
    await bed.settle()
    try #require(await Self.item(post, in: bed)?.status == .sent)
    await bed.publish(Self.deletion(of: post), on: Fix.own)
    #expect(await bed.state.outbox.isEmpty)
    #expect(try bed.store.outbox(account: Fix.account.publicKey).isEmpty)
    bed.network.setReachable(Fix.relayA, true)
    await bed.advance(by: .minutes(5))
    try #require(await bed.state.relays[Fix.relayA]?.link == .open, "the relay never came back")
    #expect(!Self.holds(Fix.relayA, post, in: bed))
  }
}
