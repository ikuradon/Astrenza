import AstrenzaCore
import FakeRelay
import NostrCrypto
import NostrKit
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// The daily look on relays that offer to compare what they have (NIP-77), in the world of `DailyLookScenarioTests`. It
/// finds what the plain question finds, with less, and a relay that does it badly changes nothing.
struct DailyLookComparisonTests {
  typealias Look = DailyLookScenarioTests

  /// The first look brought what the start had left out. A post reached the first relay an hour after its date, and the
  /// second look comes the next day.
  static func world(comparing: FakeComparison?, late: Event) -> World {
    var world = Look.world(writes: Look.lists, comparing: comparing)
    world.run(for: .minutes(30))
    world.relayPublishes(late, on: Look.relays[0])
    world.run(for: .hours(21))
    return world
  }

  static let late = Look.note(0, World.epoch - Look.hour + 60)

  /// The second look's requests by their operation, and how many events came for them.
  struct Asked: Equatable {
    var compared = 0
    var plain = 0
    var events = 0

    init(compared: Int, plain: Int, events: Int) {
      (self.compared, self.plain, self.events) = (compared, plain, events)
    }

    init(_ world: World) {
      let looks = world.syncRecords.specs.filter { id, spec in
        DailyLook.isRequest(id) && (spec.filters.first?.until ?? 0) > World.epoch + Look.hour
      }
      for (id, spec) in looks {
        if spec.operation == .compare { compared += 1 } else { plain += 1 }
        events += (world.records.requestTrail[id] ?? []).count { $0.hasPrefix("event") }
      }
    }
  }

  @Test func onlyWhatIsMissingComes() throws {
    let plain = Self.world(comparing: nil, late: Self.late)
    let compared = Self.world(comparing: .honest, late: Self.late)
    for world in [plain, compared] {
      #expect(Look.isStored(Self.late, world) && world.syncRecords.looks.count == 2)
      #expect(world.records.violations.isEmpty && world.sync?.queries.isEmpty == true)
    }
    #expect(Asked(plain).compared == 0 && Asked(plain).events > 20)
    #expect(Asked(compared) == Asked(compared: 3, plain: 0, events: 1))
    #expect(try plain.store.known(matching: Filter()).sorted() == compared.store.known(matching: Filter()).sorted())
  }

  /// Each of these costs its time, and the plain question follows on the same relay, once.
  @Test(arguments: [FakeComparison.breaksOff, .silent, .nonsense, .endless])
  func aRelayThatDoesItBadlyIsAskedPlainly(comparing: FakeComparison) { Self.expectPlain(after: comparing) }

  /// It names a few posts that nobody wrote, or more than the phone would ever ask for.
  @Test(arguments: [3, 6000])
  func aRelayThatLiesAboutWhatItHasIsAskedPlainly(count: Int) {
    Self.expectPlain(after: .claims(Self.nobodysPosts(count)))
  }

  /// Some relays send so many events for a REQ and no more, and may compare no more either. The post lies below those:
  /// what the relay did not speak of is asked for in pages.
  @Test func aRelayThatComparesItsNewestAloneIsAskedForTheRest() {
    let late = Look.note(0, World.epoch - 3 * Look.hour + 60)
    let world = Self.world(comparing: .newest(3), late: late)
    #expect(Look.isStored(late, world) && world.syncRecords.looks.count == 2)
    #expect(Asked(world) == Asked(compared: 3, plain: 0, events: 0), "the whole day is not asked for again")
    #expect(world.records.violations.isEmpty && world.sync?.queries.isEmpty == true)
  }

  static func expectPlain(after comparing: FakeComparison) {
    let world = Self.world(comparing: comparing, late: Self.late)
    #expect(Look.isStored(Self.late, world) && world.syncRecords.looks.count == 2)
    let asked = Asked(world)
    #expect(asked.compared == 3 && asked.plain >= 3 && asked.events > 20)
    #expect(world.records.violations.isEmpty && world.sync?.queries.isEmpty == true)
  }

  /// Posts no relay has, inside the time the look asks for.
  static func nobodysPosts(_ count: Int) -> [Negentropy.Item] {
    (0..<count).compactMap { index in
      let digits = String(index)
      let id = EventID(hex: String(repeating: "a", count: 64 - digits.utf8.count) + digits)
      return id.map { Negentropy.Item(createdAt: World.epoch - 3600 - Int64(index), id: $0) }
    }
  }

  /// A relay cannot bring the posts of somebody it was not asked for: here one who is followed and names other relays.
  @Test func aStrangersPostIsNotTaken() throws {
    let stranger = Look.note(1, World.epoch - 2 * Look.hour + 7)
    var world = Look.world(
      DailyLook.Kept(ended: World.epoch - 19 * Look.hour), writes: Look.lists,
      comparing: .claims([Negentropy.Item(createdAt: stranger.createdAt, id: stranger.id)]))
    world.run(for: .minutes(30))
    // The third relay holds it, and was not asked for its author.
    world.relayPublishes(stranger, on: Look.relays[2])
    world.run(for: .minutes(40))
    #expect(world.syncRecords.looks.last?.ended != nil && !Look.isStored(stranger, world))
  }

  /// A relay that says it has a post counts as one of its holders, as if it had sent it: else a third relay would be read
  /// for somebody whose own relays have everything.
  @Test func whoeverHasAPostCountsAsItsHolder() throws {
    let key = Look.people[Look.hidden].publicKey
    let post = Look.note(Look.hidden, World.epoch - 3 * Look.hour + 60)
    for ownHaveIt in [true, false] {
      var world = Look.world(
        DailyLook.Kept(ended: World.epoch - 19 * Look.hour), writes: Look.lists, comparing: .honest)
      world.run(for: .minutes(30))
      world.relayPublishes(post, on: Look.relays[2])
      if ownHaveIt { world.relayPublishes(post, on: Look.relays[1]) }
      world.run(for: .minutes(40))
      #expect(Look.isStored(post, world))
      #expect(world.sync?.plan.relaysByAuthor[key] == (ownHaveIt ? Array(Look.relays[..<2]) : Look.relays))
    }
  }
}
