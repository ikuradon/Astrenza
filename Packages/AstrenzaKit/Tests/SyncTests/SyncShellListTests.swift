import FakeRelay
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// A timeline of the people a list names, and the account's own lists (docs/spec.md, "Lists").
@Suite(.serialized, .hangCap)
struct SyncShellListTests {
  typealias Fix = SyncFixtures
  typealias World = SideWorld

  static let address = EventCoordinate(kind: 30_000, pubkey: World.person.publicKey, identifier: "friends")

  static func list(
    _ people: [TestSigner], by owner: TestSigner = World.person, at time: Int64 = Fix.now - 4000, sealed: String = ""
  ) -> Event {
    owner.sign(
      createdAt: time, kind: 30_000,
      tags: [["d", "friends"], ["title", "Friends"]] + people.map { ["p", $0.publicKey.hex] },
      content: sealed)
  }

  static func hold(_ events: [Event], in bed: SyncTestBed) throws {
    _ = try bed.store.insert(try events.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
  }

  /// The list is only where its owner writes, and the people on it are read where they write. Its owner is not one of
  /// them, and that some are private is said.
  @Test(arguments: [SyncSettings.Mode.outbox, .ownRelays])
  func thePeopleOfAListAreReadWhereTheyWrite(mode: SyncSettings.Mode) async throws {
    let bob = Fix.authors[1]
    let owners = [
      Fix.relayList(World.person, write: [Fix.relayC]),
      World.person.sign(createdAt: Fix.now - 50, kind: 1, content: "the owner's"),
    ]
    var settings = Fix.settings
    settings.mode = mode
    let bed = try World.make(
      notes: [
        Fix.bootA: owners, Fix.relayC: [Self.list([bob], sealed: "sealed")] + owners,
        Fix.relayB: Fix.notes(bob, count: 2), Fix.own: Fix.notes(bob, count: 3) + [Self.list([bob], sealed: "sealed")],
      ], settings: settings)
    await bed.discoverAndStart()
    let timeline = await bed.open(.list(Self.address))
    #expect(await timeline.authors() == [bob.publicKey])
    let stored = try bed.stored(Filter(authors: [bob.publicKey], kinds: [1])).count
    #expect(stored == (mode == .outbox ? 2 : 3))
    #expect(try bed.stored(Filter(authors: [World.person.publicKey], kinds: [1])).isEmpty)
    let state = await bed.side
    #expect(state.discovery.list == .init(isEmpty: false, hasPrivatePart: true) && state.gaps.isEmpty)
    #expect(!state.discovery.missesFollowList && state.plan?.follows == 1)
  }

  /// Not one relay has it: that is said. A list that names nobody is no such case.
  @Test func aListNobodyHasIsNotAnEmptyOne() async throws {
    let bed = try World.make()
    await bed.discoverAndStart()
    _ = await bed.open(.list(Self.address))
    var discovery = await bed.side.discovery
    #expect(discovery.missesFollowList && discovery.list == nil && discovery.phase == .finished)
    bed.network.store([Self.list([])], on: Fix.bootA)
    await bed.sync.setForeground(false)
    await bed.sync.setForeground(true)
    await bed.settle()
    discovery = await bed.side.discovery
    #expect(!discovery.missesFollowList && discovery.list == .init(isEmpty: true, hasPrivatePart: false))
  }

  /// Only the relay the address names has the list. With "Ask relays named in posts" off nothing connects there, however
  /// often it is looked for.
  @Test(arguments: [true, false]) func aRelayTheAddressNamesIsAskedOnlyWhenTheUserLetsIt(isAsked: Bool) async throws {
    var settings = Fix.settings
    settings.asksNamedRelays = isAsked
    let bed = try World.make(notes: [Fix.relayC: [Self.list([])]], settings: settings)
    await bed.discoverAndStart()
    _ = await bed.open(.list(Self.address, hints: [Fix.relayC]))
    await bed.sync.setForeground(false)
    await bed.sync.setForeground(true)
    await bed.settle()
    #expect(await bed.side.discovery.missesFollowList == !isAsked)
    #expect((bed.sockets(to: Fix.relayC) > 0) == isAsked)
  }

  /// The account puts somebody on its list, whose timeline is open: that reads them from now on, also while a relay that
  /// is asked where they write says nothing.
  @Test(arguments: [false, true]) func aChangeOfAnOpenListIsTakenOverAtOnce(isSilent: Bool) async throws {
    let (alice, bob) = (Fix.authors[0], Fix.authors[1])
    let bed = try World.make(
      notes: [Fix.own: [Self.list([alice], by: Fix.account)], Fix.relayB: Fix.notes(bob, count: 2)])
    await bed.discoverAndStart()
    let own = EventCoordinate(kind: 30_000, pubkey: Fix.account.publicKey, identifier: "friends")
    let timeline = await bed.open(.list(own))
    #expect(await timeline.authors() == [alice.publicKey])
    let changed = Self.list([alice, bob], by: Fix.account, at: Fix.now)
    bed.network.state.withLock { $0.relays[Fix.bootB]?.config.neverAnswer = isSilent }
    try await bed.sync.publish(changed)
    await bed.settle()
    #expect(await timeline.authors() == [alice.publicKey, bob.publicKey])
    if isSilent { await bed.advance(by: .seconds(60)) }
    #expect(await bed.side.discovery.followsChanges == 1)
    #expect(try bed.stored(Filter(authors: [bob.publicKey], kinds: [1])).count == 2)
    #expect(try bed.store.relays(seen: changed.id).contains(Fix.relayB) == false)
    #expect(bed.network.relay(Fix.relayB)?.events.contains { $0.id == changed.id } != true, "nobody on it is told")
  }

  /// The account changes a list whose timeline is closed: it opens with those the list names now, soon after as well.
  @Test func aChangeOfAClosedListIsThereWhenItsTimelineOpens() async throws {
    let (alice, bob) = (Fix.authors[0], Fix.authors[1])
    let own = EventCoordinate(kind: 30_000, pubkey: Fix.account.publicKey, identifier: "friends")
    let bed = try World.make(
      notes: [Fix.own: [Self.list([alice], by: Fix.account)], Fix.relayB: Fix.notes(bob, count: 2)])
    await bed.discoverAndStart()
    await bed.open(.list(own)).close()
    try await bed.sync.publish(Self.list([bob], by: Fix.account, at: Fix.now))
    await bed.advance(by: .seconds(60))
    let timeline = await bed.open(.list(own))
    #expect(await timeline.authors() == [bob.publicKey])
    #expect(try bed.stored(Filter(authors: [bob.publicKey], kinds: [1])).count == 2)
    #expect(await bed.side.plan?.follows == 1)
  }

  /// A change is written on the newest version alone: what another app wrote is found, and with silent relays there is
  /// none to go on from.
  @Test(arguments: [false, true]) func aListIsChangedOnlyWhenItsNewestIsKnown(isSilent: Bool) async throws {
    let own = EventCoordinate(kind: 30_000, pubkey: Fix.account.publicKey, identifier: "friends")
    let (old, newer) = (Self.list([], by: Fix.account), Self.list([Fix.authors[0]], by: Fix.account, at: Fix.now - 10))
    let bed = try World.make(notes: [Fix.own: [newer]], configure: [Fix.own: { $0.neverAnswer = isSilent }])
    await bed.discoverAndStart()
    try Self.hold(
      [old, Fix.account.sign(createdAt: Fix.now, kind: 10_002, tags: [["r", Fix.own.string]], content: "")], in: bed)
    let streams = await bed.sync.queryStreams.lastStream
    let question = Task { await bed.sync.newest(own) }
    #expect(await spin(until: { await bed.sync.queryStreams.lastStream > streams }))
    await bed.settle()
    await bed.advance(by: .seconds(15))
    #expect(await question.value == (isSilent ? .unknown(silent: [Fix.own]) : .newest(newer)))
  }
}
