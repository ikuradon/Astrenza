import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

// An account whose relays are gone moves to others: with its list, its posts and what it says of itself.
extension SyncShellAccountRecordTests {
  /// The account writes to `own` and to relay A, and neither answers any more; these relays do not either.
  static func gone(silent: Set<RelayURL> = []) throws -> SyncTestBed {
    let bed = try Outbox.world()
    for relay in silent.union([Fix.own, Fix.relayA]) {
      bed.network.state.withLock { $0.relays[relay]?.config.neverAnswer = true }
    }
    return bed
  }

  /// The list that names the dead relays could never be replaced if their word was needed for it: the index relays, or
  /// half of all the relays a list is looked for on, are enough.
  @Test(arguments: [[], [Fix.bootA, Fix.bootB], [Outbox.index]] as [Set<RelayURL>])
  func theListOfDeadRelaysCanBeReplaced(silent: Set<RelayURL>) async throws {
    let bed = try Self.gone(silent: silent)
    #expect(await Self.answer(bed, .relays) == .newest(Outbox.ownList))
    let newer = Self.relayList([Fix.relayC])
    bed.network.store([newer], on: silent.contains(Outbox.index) ? Fix.bootB : Outbox.index)
    #expect(await Self.answer(bed, .relays) == .newest(newer))
  }

  /// A list that was only not found, and a profile, which nobody looks for on the bootstrap relays.
  @Test func deadRelaysStayUnknownWithoutEnoughOthers() async throws {
    let bed = try Self.gone(silent: [Outbox.index, Fix.bootA])
    #expect(await Self.answer(bed, .relays) == .unknown(silent: [Fix.own, Fix.relayA, Outbox.index, Fix.bootA]))
    #expect(await Self.answer(try Self.gone(), .profile) == .unknown(silent: [Fix.own, Fix.relayA]))
  }

  /// The relay sent a newer list and this device could not write it down: the stored one is not the newest.
  @Test func anAnswerThatCouldNotBeStoredIsNoAnswer() async throws {
    let bed = try Outbox.world()
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: Self.old))], from: nil)
    bed.network.store([Self.newer], on: Fix.relayA)
    await bed.sync.writer.failWrites(of: [Self.newer.id])
    #expect(await Self.answer(bed) == .unknown(silent: []))
    await bed.sync.writer.failWrites(of: [])
    #expect(await Self.answer(bed) == .newest(Self.newer))
  }

  /// Without them others find no name on the new relay, and its empty answer makes an old copy the newest. They go there
  /// as they were signed, and are nothing the user could discard.
  @Test func anAddedRelayGetsTheProfileAndTheFollowList() async throws {
    let bed = try Outbox.world()
    let profile = Fix.account.sign(createdAt: Fix.now - 10, kind: 0, content: #"{"name":"me"}"#)
    bed.network.store([profile], on: Fix.relayA)
    bed.network.store([Self.newer], on: Fix.own)
    for record in [AccountRecord.profile, .follows] { _ = await Self.answer(bed, record) }
    bed.network.setReachable(Fix.relayC, false)
    let list = Self.relayList([Fix.own, Fix.relayC])
    try await bed.sync.publish(list)
    // The account is left at once: what the new relay lacks is known to the next run.
    await bed.sync.stop()
    let next = try Outbox.world(store: bed.store)
    await next.sync.launch()
    await next.settle()
    await next.advance(by: .minutes(1))
    for event in [profile, Self.newer] {
      #expect(Outbox.holds(Fix.relayC, event, in: next), "kind \(event.kind)")
      #expect(!Outbox.holds(Fix.own, event, in: next), "kind \(event.kind) was sent where it was")
      #expect(try bed.store.event(id: event.id) == event)
    }
    #expect(await next.state.outbox.isEmpty)
  }

  /// No relay took the profile in three days, which is why the relays were changed: one that is new to the list, or back
  /// on it, gets it all the same, and it is not left among what was not sent.
  @Test(arguments: [[Fix.own], [Fix.own, Fix.relayC]])
  func anAddedRelayGetsAProfileThatWasGivenUp(on gone: [RelayURL]) async throws {
    let bed = try Outbox.world()
    let profile = Fix.account.sign(createdAt: Fix.now - 10, kind: 0, content: #"{"name":"me"}"#)
    let entry = OutboxEntry(
      event: profile, createdAt: Fix.now - OutboxMachine.lifetime,
      relays: gone.map { OutboxRelay(relay: $0, progress: .givenUp) }, isPlanned: true)
    _ = try bed.store.insert(try #require(VerifiedEvent(verifying: profile)), outbox: entry, dropping: [])
    try await bed.sync.publish(Self.relayList([Fix.own, Fix.relayC]))
    await bed.settle()
    #expect(Outbox.holds(Fix.relayC, profile, in: bed))
    #expect(await bed.state.outbox.isEmpty)
  }

  /// The run that took the new list ended before it got to the post that waited for the old relays.
  @Test func aWaitingPostMovesWithTheNextLaunch() async throws {
    let post = Outbox.post()
    let store = try await SyncShellSendOutboxTests.waiting([post])
    _ = try store.insert([try #require(VerifiedEvent(verifying: Self.relayList([Fix.relayC])))], from: nil)
    let bed = try Outbox.world(store: store)
    for relay in [Fix.own, Fix.relayA] { bed.network.setReachable(relay, false) }
    await bed.sync.launch()
    await bed.settle()
    await bed.advance(by: .minutes(1))
    #expect(Outbox.holds(Fix.relayC, post, in: bed))
  }

  /// A relay taken off the list may ask who writes only until it has the new one, whatever the others do.
  @Test func aRelayThatHasTheNewListIsNotTheAccountsAnyMore() async throws {
    let bed = try Outbox.world()
    bed.network.setReachable(Fix.relayA, false)
    try await bed.sync.publish(Self.relayList([Fix.relayC]))
    await bed.settle()
    #expect(Outbox.holds(Fix.own, Self.relayList([Fix.relayC]), in: bed))
    #expect(await bed.sync.outboxWork.listGoesTo == [Fix.relayA])
  }
}
