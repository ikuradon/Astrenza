import Compose
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Sync
import Testing

@testable import Astrenza

extension FakeSync {
  func discard(_ id: EventID) { discarded.append(id) }
}

/// What no relay took (docs/spec.md, W6), and what an account without its key can still do.
extension AccountWriterTests {
  private func item(
    _ event: Event, _ progress: OutboxRelay.Progress = .refused, isBroadcast: Bool = false
  ) -> OutboxItem {
    let relay = OutboxRelay(
      relay: RelayURL("wss://members.example.com"), progress: progress, reason: "blocked: only members may write")
    return OutboxItem(
      OutboxEntry(
        event: event, createdAt: event.createdAt, relays: [relay], isPlanned: true, isBroadcast: isBroadcast))
  }

  /// Each with the words it is about: a reaction has none of its own. A message says it in its conversation, and what was
  /// out before is not lost.
  @Test func whatNoRelayTookIsListedTheNewestFirst() async throws {
    let writer = try await writer()
    let own = Self.signer.sign(createdAt: 1_700_000_010, kind: 1, content: "my own")
    let heart = Self.signer.sign(createdAt: 1_700_000_020, kind: 7, tags: [["e", Self.post.id.hex]], content: "+")
    let waiting = Self.signer.sign(createdAt: 1_700_000_030, kind: 1, content: "on its way")
    let message = Self.signer.sign(createdAt: 1_700_000_040, kind: GiftWrap.kind, content: "sealed")
    store.add([own, heart, waiting])
    writer.follow([
      own.id: item(own), heart.id: item(heart), waiting.id: item(waiting, .waiting), message.id: item(message),
      Self.post.id: item(Self.post, isBroadcast: true),
    ])
    #expect(writer.notSent.map(\.id) == [heart.id, own.id])
    #expect(writer.notSent.first?.item.reason == "blocked: only members may write")
    #expect(await writer.text(about: heart.id) == "a post")
    #expect(await writer.text(about: own.id) == "my own")

    // The relay refused it, so nobody has it and no deletion is asked for.
    await writer.discard(heart.id)
    #expect(await sync.discarded == [heart.id])
    #expect(await sync.published.isEmpty)
  }

  /// An answer and a repost say why not; the address of a post needs no key.
  @Test func aReadOnlyAccountSharesButNeitherAnswersNorReposts() async throws {
    let writer = try await writer(withKey: false)
    let post = try #require(HomePost(event: Self.post))
    writer.answer(post)
    #expect(writer.composing == nil && writer.problem == .readOnly)
    writer.problem = nil
    await writer.repost(Self.post.id)
    #expect(writer.problem == .readOnly)
    #expect(await sync.published.isEmpty)
    await writer.share(post)
    #expect(writer.sharing?.text.hasPrefix("nostr:nevent1") == true)
  }
}
