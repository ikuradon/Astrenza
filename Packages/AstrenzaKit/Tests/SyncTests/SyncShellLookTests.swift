import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// The daily look in the shell (docs/spec.md, "Relays and data"): when it may run, and what is kept of it.
@Suite(.serialized, .hangCap)
struct SyncShellLookTests {
  typealias Fix = SyncFixtures

  static let notes = Fix.notes(Fix.authors[0], count: 3, newest: Fix.now - 8000)

  /// Everybody is read from relays A and B, or A and C. Author 0 names all three and writes to C alone.
  /// `compares`: the relays offer NIP-77, and their documents say so.
  static func world(
    store: GRDBStore? = nil, compares: Bool = false, savesPower: @escaping @Sendable () -> Bool = { false }
  ) throws -> SyncTestBed {
    let lists = [[Fix.relayA, Fix.relayB, Fix.relayC], [Fix.relayA, Fix.relayB], [Fix.relayA, Fix.relayB]]
    let events =
      Fix.accountEvents(follows: Fix.authors)
      + zip(Fix.authors, lists + [[Fix.relayA, Fix.relayC]]).map { Fix.relayList($0, write: $1) }
    let held = [Fix.bootA: events, Fix.relayC: notes]
    let relays = [Fix.bootA, Fix.bootB, Fix.own, Fix.relayA, Fix.relayB, Fix.relayC]
    let bed = try SyncTestBed(
      account: Fix.account.publicKey,
      relays: relays.map { url in Fix.relay(url, held[url] ?? []) { $0.comparison = compares ? .honest : nil } },
      store: store, savesPower: savesPower)
    var document = RelayInformationDocument()
    document.supportedNIPs = compares ? [1, 11, 77] : [1, 11]
    for relay in relays { bed.fetcher.set(document, for: relay) }
    return bed
  }

  @Test func whatTheLookFoundIsReadFromThereAtTheNextStartToo() async throws {
    let isSaving = Mutex(true)
    let bed = try Self.world(savesPower: { isSaving.withLock { $0 } })
    let author = Fix.authors[0].publicKey
    let isStored = { try bed.store.event(id: Self.notes[0].id) != nil }
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await bed.discoverAndStart()
    #expect(await bed.sync.machine?.plan.relaysByAuthor[author] == [Fix.relayA, Fix.relayB])
    await bed.advance(by: .minutes(5))
    #expect(try !isStored(), "not in Low Power Mode")

    isSaving.withLock { $0 = false }
    await bed.sync.powerModeChanged()
    await bed.advance(by: .minutes(15))
    #expect(try isStored())
    #expect(await bed.sync.machine?.plan.relaysByAuthor[author] == [Fix.relayA, Fix.relayB, Fix.relayC])
    let kept = await bed.sync.storedLook()
    #expect(kept.ended != nil && kept.began == nil)
    await bed.sync.stop()

    let next = try Self.world(store: bed.store)
    await next.advance(by: .hours(1))
    await next.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await next.discoverAndStart()
    #expect(await next.sync.machine?.plan.relaysByAuthor[author]?.contains(Fix.relayC) == true)
    await next.advance(by: .minutes(5))
    #expect(await next.sync.storedLook() == kept, "once a day")
  }

  /// Asked with what the store holds: only the rest comes, and a relay that has a stored post, too, is noted with it.
  @Test func aRelayThatComparesSendsWhatTheStoreLacks() async throws {
    let bed = try Self.world(compares: true)
    let known = Fix.authors[1].sign(createdAt: Fix.now - 7000, kind: 1, content: "it came another way")
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await bed.discoverAndStart()
    bed.network.store([known], on: Fix.relayA)
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: known))], from: nil)
    let start = bed.transport.actions.count
    await bed.advance(by: .minutes(5))
    #expect(try bed.store.event(id: Self.notes[0].id) != nil)
    #expect(await bed.sync.machine?.plan.relaysByAuthor[Fix.authors[0].publicKey]?.contains(Fix.relayC) == true)
    #expect(try bed.store.relays(seen: known.id) == [Fix.relayA])
    let sent = bed.transport.actions[start...].compactMap { if case .send(_, let text) = $0 { text } else { nil } }
    #expect(sent.contains { $0.hasPrefix("[\"NEG-OPEN\"") })
    #expect(!sent.contains { $0.hasPrefix("[\"REQ\"") && $0.contains(known.id.hex) }, "it is here already")
  }
}
