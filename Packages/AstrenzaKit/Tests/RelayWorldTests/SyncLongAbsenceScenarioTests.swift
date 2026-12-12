import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// A long absence in the world loop: thirty authors post on four relays, the app reads an hour with the live stream,
/// goes to the background while they keep posting, and launches again from the stored coverage. Every note newer than
/// an author's stored coverage the relays hold is then stored or inside a gap row, and no recorded coverage claims a
/// note the store does not hold.
struct SyncLongAbsenceScenarioTests {
  static let authors = (0..<30).map { TestSigner(label: "absence-author-\($0)") }
  static let relays = [
    "wss://absence-a.example", "wss://absence-b.example", "wss://absence-c.example",
    "wss://absence-d.example",
  ].map(RelayURL.init)

  /// Minutes between posts of author `index`.
  static func period(_ index: Int) -> Int64 { [4, 15, 60][index % 3] }

  static func routeIndexes(_ index: Int) -> [Int] { [index % 4, (index + 1) % 4] }

  /// Every note author `index` makes with `created_at` in `[from, to)`.
  static func notes(_ index: Int, from: Int64, to: Int64) -> [Event] {
    let step = period(index) * 60
    let offset = Int64(index * 13) % step
    var first = from - ((from - offset) % step + step) % step
    if first < from { first += step }
    return stride(from: first, to: to, by: Int(step)).map { time in
      authors[index].sign(createdAt: time, kind: 1, content: "absence \(index) \(time)")
    }
  }

  static var routes: [PublicKey: AuthorRoute] {
    var routes: [PublicKey: AuthorRoute] = [:]
    for (index, author) in authors.enumerated() {
      routes[author.publicKey] = AuthorRoute(
        author: author.publicKey, relays: routeIndexes(index).map { relays[$0] }, source: .relayList)
    }
    return routes
  }

  static func setup(_ coverage: CoverageSnapshot) -> SyncSetup {
    SyncSetup(account: World.account, follows: authors.map(\.publicKey), routes: routes, coverage: coverage)
  }

  /// Four relays holding twelve hours of every author's notes before the epoch.
  static func world() -> World {
    var held: [Int: [Event]] = [:]
    for index in authors.indices {
      for event in notes(index, from: World.epoch - 12 * 3600, to: World.epoch - 30) {
        for relay in routeIndexes(index) { held[relay, default: []].append(event) }
      }
    }
    let setups = relays.indices.map { index in
      var config = FakeRelayConfig(url: relays[index])
      config.maxSubscriptions = 10
      return WorldRelaySetup(
        config: config, events: held[index] ?? [], policy: .lazy,
        auth: AuthContext(isOwnRelay: false, hasSigner: false))
    }
    var world = World(seed: 7, relays: setups, signer: nil)
    world.stepLimit = 20_000_000
    return world
  }

  /// The authors post up to `minutes` from now on, `step` minutes at a time, from `cursor` (the end of what they posted).
  static func advance(_ world: inout World, cursor: inout Int64, minutes: Int64, step: Int64) {
    for _ in 0..<(minutes / step) {
      let target = world.unixNow + step * 60
      for index in authors.indices {
        for event in notes(index, from: cursor, to: target) {
          for relay in routeIndexes(index) { world.relayPublishes(event, on: relays[relay]) }
        }
      }
      cursor = target
      world.run(for: .seconds(step * 60))
    }
  }

  @Test(arguments: [3, 8] as [Int64])
  func aRelaunchAfterALongAbsenceLeavesNoNoteUnmarked(hours: Int64) throws {
    let config = SyncConfig()
    var world = Self.world()
    world.broadcast(.foreground)
    world.startSync(Self.setup(CoverageSnapshot(kinds: config.kinds)), config: config)
    world.run(for: .seconds(120))
    var cursor = World.epoch - 30
    Self.advance(&world, cursor: &cursor, minutes: 60, step: 1)
    world.broadcast(.background)
    world.syncInput(.background)
    world.run(for: .seconds(5))
    Self.advance(&world, cursor: &cursor, minutes: hours * 60, step: 10)

    let stored = try world.storedCoverage()
    world.startSync(Self.setup(stored), config: config)
    world.broadcast(.foreground)
    world.run(for: .seconds(120))

    let sync = try #require(world.sync)
    let rows = sync.homeGaps(unixNow: world.unixNow).rows
    #expect(!rows.isEmpty, "the absence is longer than the resume's pages reach")
    var unmarked = 0
    for (index, author) in Self.authors.enumerated() {
      let ends = Self.routeIndexes(index).compactMap { stored.covered(author.publicKey, on: Self.relays[$0]).last }
      let since = (ends.map(\.upperBound).max() ?? sync.windowStart - 1) + 1
      for note in Self.notes(index, from: since, to: cursor)
      where try world.store.event(id: note.id) == nil && !rows.contains(where: { $0.contains(note.createdAt) }) {
        unmarked += 1
      }
    }
    #expect(unmarked == 0, "\(unmarked) notes newer than their author's stored coverage are neither stored nor marked")
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "\(problems)")
  }
}
