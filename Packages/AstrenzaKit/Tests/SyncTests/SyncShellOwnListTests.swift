import AstrenzaCore
import FakeRelay
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// The account's own lists (docs/spec.md, "Relays and data"): another app left the newest version on one relay alone.
@Suite(.serialized, .hangCap)
struct SyncShellOwnListTests {
  typealias Fix = SyncFixtures
  typealias Outbox = SyncShellOutboxTests
  typealias OwnRelays = SyncShellOwnRelaysTests
  typealias Records = SyncShellAccountRecordTests

  /// Six relays the account writes to, and one it only reads.
  static let written = [
    Fix.own, Fix.relayA, Fix.relayB, Fix.relayC, RelayURL("wss://fifth.example.com"),
    RelayURL("wss://sixth.example.com"),
  ]
  static let read = RelayURL("wss://read.example.com")
  static let relayList = Fix.account.sign(
    createdAt: Fix.now - 4000, kind: 10_002,
    tags: written.map { ["r", $0.string, "write"] } + [["r", read.string, "read"]], content: "")
  static let address = EventCoordinate(kind: 30_000, pubkey: Fix.account.publicKey, identifier: "friends")

  static let kinds = [10_000, 10_030]
  static let question = QuerySpec.ownLists(kinds, of: Fix.account.publicKey)

  static func emoji(_ names: [String], at time: Int64) -> Event {
    Fix.account.sign(
      createdAt: time, kind: 10_030, tags: names.map { ["emoji", $0, "https://example.com/emoji.png"] }, content: "")
  }

  static let old = emoji(["cat"], at: Fix.now - 1000)
  static let newer = emoji(["cat", "dog"], at: Fix.now - 10)

  /// Home runs and knows the account's relays, all of which hold `everywhere`.
  static func world(
    holding everywhere: [Event] = [old], silent: RelayURL? = nil, mode: SyncSettings.Mode = .outbox
  ) async throws -> SyncTestBed {
    var settings = Fix.settings
    settings.mode = mode
    settings.bootstrapRelays.append(Outbox.index.string)
    let account = Fix.accountEvents(follows: []).filter { $0.kind != 10_002 } + [relayList]
    let bed = try SyncTestBed(
      account: Fix.account.publicKey, settings: settings,
      relays: [Fix.bootA, Fix.bootB, Outbox.index].map { Fix.relay($0, account) }
        + (written + [read]).map { relay in
          Fix.relay(relay, account + everywhere) { $0.neverAnswer = relay == silent }
        })
    try OwnRelays.keep([relayList], in: bed)
    await bed.discoverAndStart()
    return bed
  }

  /// How often each relay was asked the question.
  static func asked(_ bed: SyncTestBed) -> [RelayURL: Int] {
    OwnRelays.requests(bed).mapValues { filters in filters.count { $0.kinds == kinds } }.filter { $0.value > 0 }
  }

  /// Written by a device whose clock is ahead, too.
  @Test(arguments: [written[3], written[5], read], [Fix.now - 10, Fix.now + 600])
  func theNewestVersionIsFoundOnWhicheverRelayHasIt(holder: RelayURL, date: Int64) async throws {
    let bed = try await Self.world()
    let newer = Self.emoji(["cat", "dog"], at: date)
    bed.network.store([newer], on: holder)
    let reader = QueryReader(await bed.sync.query(Self.question, readsLocal: false))
    await QueryWorld.ended(reader, in: bed)
    #expect(try bed.stored(Filter(authors: [Fix.account.publicKey], kinds: [10_030])) == [newer.id])
    #expect(Self.asked(bed) == Dictionary(uniqueKeysWithValues: (Self.written + [Self.read]).map { ($0, 1) }))
  }

  /// What the others have is there while one says nothing. A pull right after asks that one again, and nobody twice who
  /// answered; some time later all are asked again.
  @Test func aSilentRelayHoldsNothingUpAndNobodyIsAskedTwice() async throws {
    let silent = Self.written[0]
    let bed = try await Self.world(silent: silent)
    bed.network.store([Self.newer], on: Self.read)
    let first = QueryReader(await bed.sync.query(Self.question, readsLocal: false))
    await bed.settle()
    #expect(first.end == nil && first.stored.contains(Self.newer))
    let second = QueryReader(await bed.sync.query(Self.question, readsLocal: false))
    await bed.settle()
    #expect(Self.asked(bed).values.allSatisfy { $0 == 1 }, "a pull while the question runs")
    await bed.advance(by: .seconds(10))
    for reader in [first, second] {
      guard case .partial(let reasons) = reader.end else { return #expect(Bool(false), "\(reader.end as Any)") }
      #expect(reasons.contains(.stopped(silent, .timeLimit)))
    }

    let third = QueryReader(await bed.sync.query(Self.question, readsLocal: false))
    await bed.settle()
    #expect(Self.asked(bed)[silent] == 2 && Self.asked(bed).values.reduce(0, +) == 8)
    await bed.advance(by: .seconds(10))
    #expect(third.end != nil)
    _ = QueryReader(await bed.sync.query(Self.question, readsLocal: false))
    await bed.settle()
    #expect(Self.asked(bed) == [silent: 3].merging((Self.written.dropFirst() + [Self.read]).map { ($0, 2) }) { $1 })
  }

  /// "My relays only": the relays it writes to are the account's own too, for its own lists alone, and nobody else is
  /// asked.
  @Test func withMyRelaysOnlyNobodyElseIsAsked() async throws {
    let bed = try await Self.world(mode: .ownRelays)
    bed.network.store([Self.newer], on: Self.written[3])
    #expect(await OwnRelays.end(Self.question, in: bed) != .partial([.noRelay]))
    #expect(try bed.store.event(id: Self.newer.id) == Self.newer)
    #expect(OwnRelays.opened(bed) == Set(Self.written + [Self.read]))
    for relay in Self.written {
      #expect(OwnRelays.requests(bed)[relay]?.allSatisfy { $0.kinds == Self.kinds } == true, "\(relay)")
    }
  }

  /// The sets of emoji the account made, and its word that one is deleted, are as much its own as its lists are.
  @Test(arguments: [SyncSettings.Mode.outbox, .ownRelays])
  func itsSetsOfEmojiAreFoundOnWhicheverRelayHasThem(mode: SyncSettings.Mode) async throws {
    let bed = try await Self.world(mode: mode)
    let deleted = EventCoordinate(kind: 30_030, pubkey: Fix.account.publicKey, identifier: "dogs").description
    let set = Fix.account.sign(createdAt: Fix.now - 10, kind: 30_030, tags: [["d", "cats"]], content: "")
    let deletion = Fix.account.sign(createdAt: Fix.now - 10, kind: 5, tags: [["a", deleted]], content: "")
    bed.network.store([set], on: Self.written[3])
    bed.network.store([deletion], on: Self.written[5])
    for (kind, tags) in [(30_030, ["d": ["cats"]]), (5, ["a": [deleted]])] {
      await OwnRelays.end(.ownLists([kind], of: Fix.account.publicKey, tags: tags), in: bed)
      let asked = OwnRelays.requests(bed).filter { $0.value.contains { $0.kinds == [kind] } }
      #expect(Set(asked.keys) == Set(Self.written + [Self.read]), "kind \(kind)")
    }
    #expect(try bed.store.event(id: set.id) == set && bed.store.event(id: deletion.id) == deletion)
  }

  /// The lists of people that one relay has are told while another one says nothing, and that one is named then.
  @Test func theListsOfPeopleThatCameAreToldAtOnce() async throws {
    let list = Fix.account.sign(createdAt: Fix.now - 10, kind: 30_000, tags: [["d", "friends"]], content: "")
    let bed = try await Self.world(holding: [], silent: Self.written[0])
    bed.network.store([list], on: Self.read)
    let (told, begin) = (Told(), bed.clock.now)
    let silent = await SyncAnswer.wait(in: bed) { sync in
      await sync.refreshPeopleLists { await told.add(bed.clock.now - begin) }
    }
    #expect(silent == [Self.written[0]] && bed.clock.now - begin >= .seconds(10))
    #expect(await told.after.contains { $0 <= .seconds(3) })
  }

  /// On mobile data too the relays are asked that decide before a change. What is left out may have a list, which the
  /// screen says. Whoever opens it again at once asks nobody twice.
  @Test func onMobileDataAListOfPeopleIsStillLookedFor() async throws {
    let list = Fix.account.sign(createdAt: Fix.now - 10, kind: 30_000, tags: [["d", "friends"]], content: "")
    let bed = try await Self.world(holding: [])
    await bed.sync.setMobileData(true)
    bed.network.store([list], on: Self.written[3])
    let leftOut = [Self.written[5]]
    #expect(await SyncAnswer.wait(in: bed) { await $0.refreshPeopleLists {} } == leftOut)
    #expect(try bed.store.event(id: list.id) == list)
    let asked = OwnRelays.requests(bed)
    #expect(await SyncAnswer.wait(in: bed) { await $0.refreshPeopleLists {} } == leftOut)
    #expect(OwnRelays.requests(bed) == asked)
  }

  private actor Told {
    private(set) var after: [Interval] = []
    func add(_ time: Interval) { after.append(time) }
  }

  // MARK: - Before a change

  /// The first five write relays have an old one: a change of that would take away everywhere what another app wrote.
  @Test(arguments: [written[5], read])
  func aChangeStandsOnTheNewestWhereverThatIs(holder: RelayURL) async throws {
    func people(_ people: [TestSigner], at time: Int64) -> Event {
      Fix.account.sign(
        createdAt: time, kind: 30_000, tags: [["d", "friends"]] + people.map { ["p", $0.publicKey.hex] }, content: "")
    }
    let (list, newerList) = (people([], at: Fix.now - 1000), people([Fix.authors[1]], at: Fix.now - 10))
    let bed = try await Self.world(holding: [Records.old, list])
    bed.network.store([Records.newer, newerList], on: holder)
    #expect(await Records.answer(bed) == .newest(Records.newer))
    #expect(await SyncAnswer.wait(in: bed) { await $0.newest(Self.address) } == .newest(newerList))
  }

  /// A relay whose word is not needed holds the change up for a few seconds and no longer, and forbids nothing.
  @Test func aSilentReadRelayDoesNotStopAChange() async throws {
    let bed = try await Self.world(holding: [Records.newer], silent: Self.read)
    let begin = bed.clock.now
    #expect(await SyncAnswer.wait(in: bed) { await $0.newest(.follows) } == .newest(Records.newer))
    // Not the exact seconds: the clock goes on until the answer is seen, which takes a busy machine longer.
    #expect(bed.clock.now - begin < SyncConfig().queryTimeLimit)
  }
}
