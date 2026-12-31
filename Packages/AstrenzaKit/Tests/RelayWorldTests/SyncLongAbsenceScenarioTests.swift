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

  /// The same absence, beyond the initial window, then two more launches ten minutes apart that load no gap row: on
  /// each, every note newer than its author's coverage before the absence is stored or inside a gap row. A launch that
  /// counted from its window's start would leave the older part of the absence without a row.
  @Test func theOlderPartOfAnAbsenceKeepsItsRowOverTwoRelaunches() throws {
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
    Self.advance(&world, cursor: &cursor, minutes: 8 * 60, step: 10)
    let before = try world.storedCoverage()

    for launch in 1...3 {
      world.startSync(Self.setup(try world.storedCoverage()), config: config)
      world.broadcast(.foreground)
      // What is written meanwhile reaches the relays at once: a pong ends the live stretch within these two minutes.
      Self.advance(&world, cursor: &cursor, minutes: 2, step: 1)
      let sync = try #require(world.sync)
      #expect(sync.windowStart > World.epoch + 3600, "the absence reaches below the window")
      let rows = sync.homeGaps(unixNow: world.unixNow).rows
      var unmarked = 0
      for (index, author) in Self.authors.enumerated() {
        let ends = Self.routeIndexes(index).compactMap { before.covered(author.publicKey, on: Self.relays[$0]).last }
        let since = (ends.map(\.upperBound).max() ?? sync.windowStart - 1) + 1
        for note in Self.notes(index, from: since, to: cursor)
        where try world.store.event(id: note.id) == nil && !rows.contains(where: { $0.contains(note.createdAt) }) {
          unmarked += 1
        }
      }
      #expect(unmarked == 0, "launch \(launch): \(unmarked) notes of the absence are neither stored nor marked")
      world.broadcast(.background)
      world.syncInput(.background)
      world.run(for: .seconds(5))
      Self.advance(&world, cursor: &cursor, minutes: 10, step: 10)
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "\(problems)")
  }

  /// Back after a long absence without a relaunch (decision 0002, "Live coverage"): the hour read live is recorded when
  /// the app leaves, so the foreground's resume pages from where the stream ended. Every note the relays hold and the
  /// store does not is inside a gap row that sits where the list jumps, above every note read live, except those of the
  /// live overlap and the last posting step before leaving (the stream's piece ends the overlap before the last message
  /// heard; the authors post every minute). Paged coverage alone would put the row below the whole hour read.
  @Test(arguments: [3, 8] as [Int64])
  func aReturnWithoutARelaunchJumpsOnlyAtAGapRow(hours: Int64) throws {
    let config = SyncConfig()
    var world = Self.world()
    world.broadcast(.foreground)
    world.startSync(Self.setup(CoverageSnapshot(kinds: config.kinds)), config: config)
    world.run(for: .seconds(120))
    var cursor = World.epoch - 30
    Self.advance(&world, cursor: &cursor, minutes: 60, step: 1)
    world.syncInput(.background)
    let left = world.unixNow
    world.broadcast(.background)
    world.run(for: .seconds(5))
    Self.advance(&world, cursor: &cursor, minutes: hours * 60, step: 10)
    world.broadcast(.foreground)
    world.syncInput(.foreground)
    world.run(for: .seconds(120))

    let sync = try #require(world.sync)
    let rows = sync.homeGaps(unixNow: world.unixNow).rows
    #expect(!rows.isEmpty, "the absence is longer than the resume's pages reach")
    var stored: [Int64] = []
    var missing: [Int64] = []
    for index in Self.authors.indices {
      for note in Self.notes(index, from: World.epoch, to: cursor) {
        if try world.store.event(id: note.id) != nil {
          stored.append(note.createdAt)
        } else {
          missing.append(note.createdAt)
        }
      }
    }
    #expect(stored.count > 100, "the hour read live is stored")
    let lastRead = left - config.liveOverlap - 60
    let unmarked = missing.filter { time in
      let below = stored.filter { $0 < min(time, lastRead) }.max()
      return !rows.contains { $0.contains(time) && $0.lowerBound > (below ?? Int64.min) }
    }
    #expect(unmarked.isEmpty, "\(unmarked.count) of \(missing.count) missing notes have no gap row at their jump")
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "\(problems)")
  }
}
