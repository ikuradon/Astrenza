import FakeRelay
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

/// The follow list, the relay list and the profile are each replaced as a whole, so one written from an old list takes
/// everything made since with it (spec, "Writing").
@Suite(.serialized, .hangCap)
struct SyncShellAccountRecordTests {
  typealias Fix = SyncFixtures
  typealias Outbox = SyncShellOutboxTests

  static func list(at time: Int64, _ people: [TestSigner]) -> Event {
    Fix.account.sign(createdAt: time, kind: 3, tags: people.map { ["p", $0.publicKey.hex] }, content: "")
  }

  static let old = list(at: Fix.now - 1000, [Fix.authors[1]])
  static let newer = list(at: Fix.now - 10, [Fix.authors[1], Fix.authors[2]])

  /// The answer, with the relays' answers delivered and the time gone that a silent one takes.
  static func answer(_ bed: SyncTestBed, _ record: AccountRecord = .follows) async -> NewestRecord {
    let found = Mutex<NewestRecord?>(nil)
    let streams = await bed.sync.queryStreams.lastStream
    let question = Task {
      let answer = await bed.sync.newest(record)
      found.withLock { $0 = answer }
    }
    while found.withLock({ $0 == nil }) {
      // Again and again once relays are asked: the clock may move before a group's time limit is set.
      if await bed.sync.queryStreams.lastStream > streams {
        await bed.settle()
        await bed.advance(by: .seconds(15))
      }
      await Task.yield()
    }
    await question.value
    return found.withLock { $0 } ?? .unknown(silent: [])
  }

  /// Another app changed the list after this device read it.
  @Test func theNewestListIsAskedFromTheRelays() async throws {
    let bed = try Outbox.world()
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: Self.old))], from: nil)
    bed.network.store([Self.newer], on: Fix.relayA)
    #expect(await Self.answer(bed) == .newest(Self.newer))
  }

  /// No relay answers: what this device holds may be old, and nothing may be written from it.
  @Test func aListNobodyConfirmedIsUnknown() async throws {
    let bed = try Outbox.world(own: { $0.neverAnswer = true }, relayA: { $0.neverAnswer = true })
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: Self.old))], from: nil)
    #expect(await Self.answer(bed) == .unknown(silent: [Fix.own, Fix.relayA]))
  }

  /// In "own relays" mode everything is read from the read relays. Their word is none about a list that another app wrote
  /// to the write relays, here to one of two.
  @Test func aReadRelaysAnswerDoesNotCount() async throws {
    let bed = try Outbox.world(own: { $0.neverAnswer = true }, adjust: { $0.mode = .ownRelays })
    let split = Fix.account.sign(
      createdAt: Fix.now - 50, kind: 10_002,
      tags: [["r", Fix.relayC.string, "read"], ["r", Fix.own.string, "write"], ["r", Fix.relayA.string, "write"]],
      content: "")
    for event in [split, Self.old] {
      _ = try bed.store.insert([try #require(VerifiedEvent(verifying: event))], from: nil)
    }
    bed.network.store([Self.newer], on: Fix.relayA)
    #expect(await Self.answer(bed) == .newest(Self.newer))
    bed.network.setReachable(Fix.relayA, false)
    await bed.drop(Fix.relayA)
    #expect(
      await Self.answer(bed) == .unknown(silent: [Fix.own, Fix.relayA]),
      "the read relay's empty answer was taken for the write relays'")
  }

  /// "My relays only", whose relays are all gone: the way to a new relay list is the one of every other mode, or the
  /// account could never leave them.
  @Test func withMyRelaysOnlyAListWhoseRelaysAreGoneIsLookedForElsewhere() async throws {
    let bed = try Outbox.world(adjust: { $0.mode = .ownRelays })
    let both = Self.relayList([Fix.own, Fix.relayA], at: Fix.now - 50)
    let moved = Self.relayList([Fix.relayC])
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: both))], from: nil)
    bed.network.store([moved], on: Fix.bootA)
    for relay in [Fix.own, Fix.relayA] { bed.network.setReachable(relay, false) }
    #expect(await Self.answer(bed, .relays) == .newest(moved))
  }

  /// Another app moved the account and told its new relays and the index relays alone. A change made here goes to the
  /// index relays with a newer date, so what they have must be in it, whatever the account reads.
  @Test func withMyRelaysOnlyAChangeStandsOnWhatTheIndexRelaysHave() async throws {
    let bed = try Outbox.world(adjust: { $0.mode = .ownRelays })
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: Self.old))], from: nil)
    for relay in [Fix.own, Fix.relayA] { bed.network.store([Self.old], on: relay) }
    bed.network.store([Self.newer], on: Outbox.index)
    #expect(await Self.answer(bed) == .newest(Self.newer))
  }

  /// Two of three write relays failed before and are left out of every plan: the third is not the half it takes.
  @Test func aRelayLeftOutAfterFailuresCountsAsSilent() async throws {
    let bed = try Outbox.world()
    let three = Fix.account.sign(
      createdAt: Fix.now - 50, kind: 10_002,
      tags: [Fix.own, Fix.relayA, Fix.relayC].map { ["r", $0.string] }, content: "")
    for event in [three, Self.old] {
      _ = try bed.store.insert([try #require(VerifiedEvent(verifying: event))], from: nil)
    }
    for relay in [Fix.relayA, Fix.relayC] { bed.network.setReachable(relay, false) }
    await bed.discoverAndStart()
    await bed.advance(by: .minutes(2))
    #expect(await Self.answer(bed) == .unknown(silent: [Fix.relayA, Fix.relayC]))
  }

  /// The device that wrote the newest list has a clock that is ahead of this one's.
  @Test func aListFromTheFutureIsFound() async throws {
    let bed = try Outbox.world()
    let ahead = Self.list(at: Fix.now + 600, [Fix.authors[1], Fix.authors[2]])
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: Self.old))], from: nil)
    bed.network.store([ahead], on: Fix.relayA)
    #expect(await Self.answer(bed) == .newest(ahead))
  }

  /// "None" would write a list of one person over a list that only was not found.
  @Test(arguments: [nil, Fix.relayA, Outbox.index])
  func noListIsBelievedOnlyWhenEveryRelayAnswered(silent: RelayURL?) async throws {
    let bed = try Outbox.world(relayA: { $0.neverAnswer = silent == Fix.relayA })
    await bed.discoverAndStart()
    if silent == Outbox.index { bed.network.setReachable(Outbox.index, false) }
    #expect(await Self.answer(bed) == (silent.map { .unknown(silent: [$0]) } ?? .none))
  }

  /// The new list goes to the account's relays and to the index relays, where a new device looks for it, not to the
  /// people it names; Home reads the new person from then on.
  @Test func aNewListReachesTheIndexRelaysAndHome() async throws {
    let bed = try Outbox.world()
    for relay in [Fix.own, Fix.bootA] { bed.network.store([Self.old], on: relay) }
    await bed.discoverAndStart()
    #expect(await bed.sync.discoveryResult?.follows == [Fix.authors[1].publicKey])
    try await bed.sync.publish(Self.newer)
    await bed.settle()
    await bed.advance(by: .seconds(60))
    for relay in [Fix.own, Fix.relayA, Outbox.index] { #expect(Outbox.holds(relay, Self.newer, in: bed), "\(relay)") }
    #expect(!Outbox.holds(Fix.relayC, Self.newer, in: bed), "sent to a followed person's relay")
    #expect(await bed.sync.discoveryResult?.follows == RelayLists.follows(contactList: Self.newer))
  }

  /// The new list goes where the old one said, or others go on reading that one: also to a relay that is not on it any
  /// more and wants to know who writes.
  @Test func aRelayTakenOffTheListGetsTheNewOne() async throws {
    let bed = try Outbox.world(own: { $0.authRequiredForWrites = true })
    await bed.sync.setSigner(SyncShellAuthTests.Signer())
    let list = Self.relayList([Fix.relayC])
    try await bed.sync.publish(list)
    await bed.settle()
    await bed.advance(by: .minutes(1))
    for relay in [Fix.own, Fix.relayA, Fix.relayC, Outbox.index] {
      #expect(Outbox.holds(relay, list, in: bed), "\(relay)")
    }
    #expect(!Outbox.holds(Fix.bootA, list, in: bed))
  }

  /// The relays of the old list are gone, which is why it was changed: Home and Mentions read from the new one, and the
  /// post that waited for the old ones goes there.
  @Test func aNewRelayListIsUsedAtOnce() async throws {
    let bed = try Outbox.world()
    bed.network.store([Self.old], on: Fix.bootA)
    await bed.discoverAndStart()
    #expect(await bed.state.discovery.account?.inboxRelays == [Fix.own])
    for relay in [Fix.own, Fix.relayA] {
      bed.network.setReachable(relay, false)
      await bed.drop(relay)
    }
    let post = Outbox.post()
    try await bed.sync.publish(post)
    await bed.advance(by: .minutes(1))
    #expect(await Outbox.item(post, in: bed)?.status == .waiting)
    try await bed.sync.publish(Self.relayList([Fix.relayC]))
    await bed.settle()
    await bed.advance(by: .minutes(1))
    #expect(Outbox.holds(Fix.relayC, post, in: bed))
    #expect(await bed.state.discovery.account?.inboxRelays == [Fix.relayC])
    #expect(await bed.sync.machine?.ownReadRelays == [Fix.relayC])
  }

  // MARK: An account without a relay list

  /// Nothing is known of the account; the relays the app looks for lists on, one of them maybe silent.
  static func unlisted(silent: RelayURL? = nil) throws -> SyncTestBed {
    var settings = Fix.settings
    settings.bootstrapRelays.append(Outbox.index.string)
    return try SyncTestBed(
      account: Fix.account.publicKey, settings: settings,
      relays: [Fix.bootA, Fix.bootB, Outbox.index, Fix.relayC].map { relay in
        Fix.relay(relay) { $0.neverAnswer = relay == silent }
      })
  }

  static func relayList(_ relays: [RelayURL], at time: Int64 = Fix.now) -> Event {
    Fix.account.sign(createdAt: time, kind: 10_002, tags: relays.map { ["r", $0.string] }, content: "")
  }

  /// A first list written over one that was only not found would take its relays away: every relay the app looks for
  /// lists on must say that there is none.
  @Test(arguments: [nil, Fix.bootB, Outbox.index])
  func aFirstRelayListNeedsEveryBootstrapRelaysAnswer(silent: RelayURL?) async throws {
    let bed = try Self.unlisted(silent: silent)
    #expect(await Self.answer(bed, .relays) == (silent.map { .unknown(silent: [$0]) } ?? .none))
    let list = Self.relayList([Fix.relayC])
    bed.network.store([list], on: Fix.bootA)
    #expect(await Self.answer(bed, .relays) == .newest(list))
  }

  @Test func theFirstRelayListLetsTheAccountWrite() async throws {
    let bed = try Self.unlisted()
    await bed.discoverAndStart()
    await #expect(throws: PublishError.noWriteRelays) { try await bed.sync.publish(Outbox.post()) }
    let list = Self.relayList([Fix.relayC])
    try await bed.sync.publish(list)
    try await bed.sync.publish(Outbox.post())
    await bed.settle()
    for relay in [Fix.relayC, Outbox.index] { #expect(Outbox.holds(relay, list, in: bed), "\(relay)") }
    #expect(Outbox.holds(Fix.relayC, Outbox.post(), in: bed))
  }

  /// Five of six write relays know of no profile. That is not the word of all of them.
  @Test func aFirstProfileNeedsEveryWriteRelaysAnswer() async throws {
    let bed = try Outbox.world()
    bed.network.add(Fix.relay(Fix.relayB))
    let six = Self.relayList([Fix.own, Fix.relayA, Fix.relayC, Fix.bootA, Fix.bootB, Fix.relayB])
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: six))], from: nil)
    #expect(await Self.answer(bed, .profile) == .none)
    let profile = Fix.account.sign(createdAt: Fix.now - 10, kind: 0, content: "{}")
    bed.network.store([profile], on: Fix.relayB)
    #expect(await Self.answer(bed, .profile) == .newest(profile))
  }
}
