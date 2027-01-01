import Compose
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

/// The account's list of pinned posts (docs/spec.md, "Profile"), changed on top of the newest one.
struct PinListDraftsTests {
  private let me = TestSigner(label: "pins-me")
  private let bob = TestSigner(label: "pins-bob").publicKey
  private let now: Int64 = 1_700_000_100

  private func post(_ number: Int64) -> EventID { me.sign(createdAt: number, kind: 1, content: "post \(number)").id }

  /// The list may come from another app: what it holds stays, in its order, whatever this app knows of it. The new pin
  /// is the last, and so the newest.
  @Test func aPinIsAddedToAListOfAnotherAppAndNothingInItIsLost() throws {
    let tags: [NostrKit.Tag] = [
      ["e", post(1).hex, "wss://old.example.com", me.publicKey.hex], ["title", "Best of"], ["e", post(2).hex],
      ["a", "30023:\(me.publicKey.hex):essay"], ["e", "no id"],
    ]
    let list = me.sign(createdAt: now + 500, kind: 10_001, tags: tags, content: "a private part")
    let pinned = try #require(
      EventDraft.pinList(
        list, pinning: post(3), by: bob, true, seenOn: RelayURL("wss://relay.example.com"), createdAt: now))
    #expect(pinned.kind == 10_001 && pinned.content == "a private part" && pinned.createdAt == now + 501)
    #expect(pinned.tags == tags + [["e", post(3).hex, "wss://relay.example.com", bob.hex]])
    let unpinned = try #require(EventDraft.pinList(list, pinning: post(1), by: me.publicKey, false, createdAt: now))
    #expect(unpinned.tags == Array(tags.dropFirst()) && unpinned.content == "a private part")
    #expect(EventDraft.pinList(list, pinning: post(2), by: me.publicKey, true, createdAt: now) == nil)
    #expect(EventDraft.pinList(nil, pinning: post(1), by: me.publicKey, false, createdAt: now) == nil)
    // Without a relay its place stays empty.
    #expect(
      EventDraft.pinList(nil, pinning: post(1), by: bob, true, createdAt: now)?.tags
        == [["e", post(1).hex, "", bob.hex]])
  }
}
