import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// The daily look in the world loop (docs/spec.md, "Relays and data"). Three people write to relays A and B. One more
/// names A, B and C and is read from the first two, but writes to C alone, which is open for the fifth.
struct DailyLookScenarioTests {
  static let relays = ["a", "b", "c"].map { RelayURL("wss://" + "look-\($0).example") }
  static let people = (0..<5).map { TestSigner(label: "look-author-\($0)") }
  static let lists = [[0, 1], [0, 1], [0, 1], [0, 1, 2], [0, 2]]
  static let writes = [[0, 1], [0, 1], [0, 1], [2], [0, 2]]
  /// The one who writes to the third relay of their list alone.
  static let hidden = 3
  static let hour: Int64 = 3600

  static func note(_ person: Int, _ time: Int64) -> Event {
    people[person].sign(createdAt: time, kind: 1, content: "look \(person) \(time)")
  }

  static func setup(_ kept: DailyLook.Kept) -> SyncSetup {
    let routes = people.enumerated().map { index, person in
      let list = lists[index].map { relays[$0] }
      return (person.publicKey, AuthorRoute(author: person.publicKey, relays: list, source: .relayList))
    }
    var setup = SyncSetup(
      account: World.account, follows: people.map(\.publicKey), routes: Dictionary(uniqueKeysWithValues: routes),
      coverage: CoverageSnapshot(kinds: SyncConfig().kinds))
    setup.look = kept
    return setup
  }

  /// Everybody wrote every two hours for a day.
  static func world(
    _ kept: DailyLook.Kept = .init(), writes: [[Int]] = writes, metered: Bool = false, mode: ReadMode = .outbox,
    comparing: FakeComparison? = nil
  ) -> World {
    var held: [Int: [Event]] = [:]
    for person in people.indices {
      for time in stride(from: World.epoch - 23 * hour, to: World.epoch, by: Int(2 * hour)) {
        for relay in writes[person] { held[relay, default: []].append(note(person, time)) }
      }
    }
    let setups = relays.indices.map {
      var config = FakeRelayConfig(url: relays[$0])
      config.comparison = comparing
      return WorldRelaySetup(config: config, events: held[$0] ?? [], policy: .lazy, auth: SyncPool.readOnly)
    }
    var world = World(seed: 3, relays: setups, signer: nil)
    world.stepLimit = 2_000_000
    world.broadcast(.foreground)
    var config = SyncConfig()
    (config.looks, config.mode) = (true, mode)
    var setup = setup(kept)
    if mode == .ownRelays { setup.ownReadRelays = relays }
    world.startSync(setup, config: config)
    world.syncInput(.meteredPath(metered))
    return world
  }

  /// The relays the look asked, in order.
  static func looked(_ world: World) -> [RelayURL] {
    world.syncRecords.submitted.filter { DailyLook.isRequest($0.key) }
      .sorted {
        Int($0.key.raw.split(separator: "-").last ?? "") ?? 0 < Int($1.key.raw.split(separator: "-").last ?? "") ?? 0
      }
      .map(\.value)
  }

  static func isStored(_ note: Event, _ world: World) -> Bool { (try? world.store.event(id: note.id)) != nil }

  @Test func whoWritesToAThirdRelayIsFoundAndReadFromThereFromThenOn() throws {
    let key = Self.people[Self.hidden].publicKey
    var world = Self.world()
    world.run(for: .seconds(55))
    #expect(world.sync?.plan.relaysByAuthor[key] == Array(Self.relays[..<2]))
    let old = Self.note(Self.hidden, World.epoch - 3 * Self.hour)
    #expect(Self.looked(world).isEmpty && !Self.isStored(old, world))

    world.run(for: .seconds(60))
    #expect(Self.isStored(old, world), "the look asked the third relay for them")
    #expect(world.syncRecords.looks.last?.ended != nil)
    #expect(world.sync?.plan.relaysByAuthor[key] == Self.relays)
    #expect(world.sync?.plan.relaysByAuthor.values.count { $0.contains(Self.relays[2]) } == 2, "nobody else")

    // The next day's come live.
    let looks = Self.looked(world).count
    world.run(for: .hours(10))
    let new = Self.note(Self.hidden, world.unixNow)
    world.relayPublishes(new, on: Self.relays[2])
    world.run(for: .seconds(5))
    #expect(Self.isStored(new, world) && Self.looked(world).count == looks)
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "\(problems)")
  }

  /// A post that reached a relay hours after its date is never asked for again: its time is covered. The look finds it,
  /// and changes neither what is covered nor what is missing.
  @Test func whatReachedARelayLateComesInAndClaimsNothing() throws {
    var world = Self.world(DailyLook.Kept(ended: World.epoch - 19 * Self.hour), writes: Self.lists)
    world.run(for: .minutes(30))
    let late = Self.note(0, World.epoch - 4 * Self.hour + 60)
    world.relayPublishes(late, on: Self.relays[0])
    world.run(for: .minutes(29))
    #expect(!Self.isStored(late, world) && Self.looked(world).isEmpty, "19 hours after the last one")

    let before = try #require(world.sync)
    let recorded = world.syncRecords.recorded
    world.run(for: .minutes(5))
    let after = try #require(world.sync)
    #expect(Self.isStored(late, world) && world.syncRecords.looks.last?.ended != nil)
    #expect(after.coverage == before.coverage && world.syncRecords.recorded == recorded)
    #expect(after.homeGaps(unixNow: World.epoch).rows == before.homeGaps(unixNow: World.epoch).rows)
    #expect(after.queries.isEmpty && after.fills == before.fills)
  }

  @Test(arguments: [(true, ReadMode.outbox), (false, .ownRelays)])
  func onMobileDataAndWithTheOwnRelaysAloneNobodyLooks(metered: Bool, mode: ReadMode) {
    var world = Self.world(metered: metered, mode: mode)
    world.run(for: .minutes(30))
    #expect(Self.looked(world).isEmpty && world.syncRecords.looks.isEmpty)
  }

  /// Cut when the app is left: the relays that were asked are not asked again, the others are, a minute after the
  /// return.
  @Test func aLookThatWasCutGoesOnWithTheOtherRelays() throws {
    var world = Self.world()
    world.run(for: .seconds(30))
    world.reconfigure(Self.relays[2]) { $0.neverAnswer = true }
    world.run(for: .seconds(33))
    #expect(world.sync?.isLooking == true, "it waits for the third relay")
    world.syncInput(.background)
    world.broadcast(.background)
    #expect(world.syncRecords.looks.last == .init(began: World.epoch + 60, asked: Set(Self.relays[..<2])))
    world.reconfigure(Self.relays[2]) { $0.neverAnswer = false }
    let first = Self.looked(world).count
    world.run(for: .hours(1))
    world.broadcast(.foreground)
    world.syncInput(.foreground)
    world.run(for: .seconds(59))
    #expect(Self.looked(world).count == first)
    world.run(for: .seconds(60))
    #expect(Set(Self.looked(world).dropFirst(first)) == [Self.relays[2]])
    #expect(world.syncRecords.looks.last?.ended != nil)
  }
}
