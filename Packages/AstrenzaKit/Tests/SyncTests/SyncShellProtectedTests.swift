import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// A protected post of the account's (NIP-70; docs/spec.md, "Protected posts") goes to its own write relays, and to
/// nobody else's on any way.
@Suite(.serialized, .hangCap)
struct SyncShellProtectedTests {
  typealias Fix = SyncFixtures
  typealias Outbox = SyncShellOutboxTests

  /// An answer to somebody who reads relay C, as the index relay knows.
  static let reply = Fix.account.sign(
    createdAt: Fix.now, kind: 1,
    tags: [
      ["e", String(repeating: "7", count: 64), "", "root"], ["p", Outbox.person.publicKey.hex, Fix.relayC.string],
      Event.protectionTag,
    ], content: "for my own relays")

  private static func isAtHomeAlone(_ bed: SyncTestBed) -> Bool {
    Outbox.holds(Fix.own, reply, in: bed) && Outbox.holds(Fix.relayA, reply, in: bed)
      && [Fix.relayC, Fix.bootA, Fix.bootB, Outbox.index].allSatisfy { !Outbox.holds($0, reply, in: bed) }
  }

  /// Nor is anybody asked where the person reads: that would tell whom the post is for.
  @Test func itGoesToTheOwnWriteRelaysAlone() async throws {
    let bed = try Outbox.world()
    try await bed.sync.publish(Self.reply)
    await bed.settle()
    #expect(Self.isAtHomeAlone(bed))
    #expect(SyncShellSendOutboxTests.opened(bed) == [Fix.own, Fix.relayA])
    // Nor does its deletion go further.
    let deletion = Outbox.deletion(of: Self.reply)
    try await bed.sync.publish(deletion)
    await bed.settle()
    #expect(Outbox.holds(Fix.own, deletion, in: bed) && !Outbox.holds(Fix.relayC, deletion, in: bed))
  }

  /// Written offline, and the app was closed: the next launch knows the person's relays by then, and an account that is
  /// not shown sends what waits, too.
  @Test(arguments: [true, false])
  func afterARelaunchItGoesNoFurther(isShown: Bool) async throws {
    let first = try Outbox.world()
    await Outbox.offline(first)
    try await first.sync.publish(Self.reply)
    await first.settle()
    await first.sync.stop()
    let list = Outbox.person.sign(
      createdAt: Fix.now - 50, kind: 10_002, tags: [["r", Fix.relayC.string, "read"]], content: "")
    _ = try first.store.insert([try #require(VerifiedEvent(verifying: list))], from: nil)

    let bed = try Outbox.world(store: first.store)
    if isShown {
      await bed.sync.launch()
      await bed.settle()
    } else {
      guard await SyncShellSendOutboxTests.Sending.start(on: bed).ends() else { return }
    }
    #expect(Self.isAtHomeAlone(bed))
    #expect(await bed.state.outbox.isEmpty)
  }

  /// No relay took it at first. Another try begins with the search for its relays, and a relay list that came meanwhile
  /// moves it to the account's new one.
  @Test func triedAgainItGoesNoFurther() async throws {
    let bed = try Outbox.world(own: { $0.authRequiredForWrites = true }, relayA: { $0.authRequiredForWrites = true })
    try await bed.sync.publish(Self.reply)
    await bed.settle()
    #expect(await Outbox.item(Self.reply, in: bed)?.status == .failed)
    bed.network.state.withLock {
      $0.relays[Fix.own]?.config.authRequiredForWrites = false
      $0.relays[Fix.relayA]?.config.authRequiredForWrites = false
    }
    await bed.sync.retry(Self.reply.id)
    await bed.settle()
    #expect(Self.isAtHomeAlone(bed))
    // "Try again" for one relay that lost it, and the page's list of relays, with one that is not the account's among them.
    try await bed.sync.broadcast(Self.reply.id, to: [Fix.relayC, Fix.own])
    await bed.settle()
    #expect(Self.isAtHomeAlone(bed))
  }
}
