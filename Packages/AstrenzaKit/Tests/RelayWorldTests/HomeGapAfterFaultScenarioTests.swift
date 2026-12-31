import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Home after three hours away on mobile data, when something went wrong before or after: posts are missing all the
/// same, and their marker stands where the list jumps.
@MainActor
struct HomeGapAfterFaultScenarioTests {
  typealias Absence = SyncLongAbsenceScenarioTests
  typealias Marker = HomeGapMarkerScenarioTests

  /// The relays send their newest posts and then the new ones, and close or never answer the question for what came
  /// before.
  @Test(arguments: [nil, "error: busy"])
  func whatTheRelaysDidNotSendAfterTheirNewestPageHasAMarker(refusal: String?) throws {
    var (world, cursor) = Marker.anHourRead
    let home = try ShownHome(world)
    let read = try #require(home.source.rowIDs.first)
    let left = world.unixNow
    Marker.away(&world, cursor: &cursor, minutes: 3 * 60)
    let back = world.unixNow
    for relay in Absence.relays { world.reconfigure(relay) { ($0.servesFrom, $0.olderReason) = (back, refusal) } }
    world.broadcast(.foreground)
    world.syncInput(.foreground)
    for _ in 0..<60 where home.markers.isEmpty { try home.follow(&world, frames: 1, every: .seconds(1)) }

    let marker = try #require(home.markers.first)
    #expect(home.markers.count == 1)
    #expect(home.source.index(of: read) == home.source.index(of: marker).map { $0 + 1 })
    #expect(try #require(world.sync).unanswered.isEmpty, "they are not among the unreachable as well")
    // A pull asks the relays once more, and the marker does not leave meanwhile.
    world.syncInput(.resume)
    for _ in 0..<60 {
      try home.follow(&world, frames: 1, every: .seconds(1))
      #expect(home.markers == [marker])
    }

    for relay in Absence.relays { world.reconfigure(relay) { $0.servesFrom = nil } }
    var taps = 0
    while let marker = home.markers.first, taps < 10 {
      taps += 1
      try home.tap(marker, in: &world)
    }
    #expect(home.markers.isEmpty)
    let missed = Absence.authors.indices.flatMap { Absence.notes($0, from: left, to: cursor) }
    #expect(missed.allSatisfy(home.shows), "after \(taps) taps")
  }

  /// Ten minutes are within the newest pages of relays that answer in full. One that refuses at once makes no marker while
  /// the others are still asked for the same people: it would leave again a moment later.
  @Test func oneRelayThatRefusesMakesNoMarkerWhileTheOthersAreAsked() throws {
    var (world, cursor) = Marker.anHourRead
    let home = try ShownHome(world)
    let before = home.source.rowIDs.count
    Marker.away(&world, cursor: &cursor, minutes: 10)
    let back = world.unixNow
    world.reconfigure(Absence.relays[0]) { ($0.servesFrom, $0.olderReason) = (back, "error: busy") }
    for relay in Absence.relays.dropFirst() { world.reconfigure(relay) { $0.neverAnswer = true } }
    world.broadcast(.foreground)
    world.syncInput(.foreground)
    for _ in 0..<50 {
      try home.follow(&world, frames: 1)
      #expect(home.markers.isEmpty)
    }
    #expect(world.sync?.resumingRelays == Set(Absence.relays.dropFirst()))
    #expect(home.source.rowIDs.count > before)
  }

  /// What went wrong around a run of the app that was ended while it read.
  enum Fault: CaseIterable {
    case none, aRelayCameBackBefore, theNetworkWentAfter
  }

  /// Such a run recorded nothing of what its streams brought, so everybody is missing since it began, but the posts of
  /// its last hour are there: the list jumps where it ended.
  @Test(arguments: Fault.allCases)
  func theMarkerStandsWhereTheAppWasEndedWhileItRead(fault: Fault) throws {
    var (world, cursor) = Marker.anHourRead
    Marker.away(&world, cursor: &cursor, minutes: 10)
    world.startSync(try HomeGapOfOnePersonScenarioTests.setup(world), config: SyncConfig())
    world.syncInput(.meteredPath(true))
    world.broadcast(.foreground)
    world.syncInput(.foreground)
    world.run(for: .seconds(60))
    Absence.advance(&world, cursor: &cursor, minutes: 40, step: 1)
    if fault == .aRelayCameBackBefore { world.relayDrops(HomeGapOfOnePersonScenarioTests.relay) }
    Absence.advance(&world, cursor: &cursor, minutes: 10, step: 1)
    var home = try ShownHome(world)
    let read = try #require(home.source.rowIDs.first)
    let ended = world.unixNow
    let setup = try HomeGapOfOnePersonScenarioTests.setup(world)
    Self.end(&world)
    Absence.advance(&world, cursor: &cursor, minutes: 3 * 60, step: 10)

    world.startSync(setup, config: SyncConfig())
    world.syncInput(.meteredPath(true))
    home = try ShownHome(world, at: read)
    world.broadcast(.foreground)
    world.syncInput(.foreground)
    if fault == .theNetworkWentAfter {
      world.setPath(available: false)
      world.run(for: .seconds(1))
      world.setPath(available: true)
    }
    try home.follow(&world, frames: 100)
    let marker = try #require(home.markers.first)
    #expect(home.markers.count == 1)
    #expect(home.source.index(of: read) == home.source.index(of: marker).map { $0 + 1 })

    var taps = 0
    while let marker = home.markers.first, taps < 10 {
      taps += 1
      try home.tap(marker, in: &world)
    }
    #expect(home.markers.isEmpty)
    let missed = Absence.authors.indices.flatMap { Absence.notes($0, from: ended, to: cursor) }
    #expect(missed.allSatisfy(home.shows), "after \(taps) taps")
  }

  /// The app is ended while it reads: its sync hears of nothing any more, and what it asked for goes with it.
  private static func end(_ world: inout World) {
    let asked = world.syncRecords.submitted.sorted { $0.key.description < $1.key.description }
    world.createSync(config: SyncConfig())
    for (id, relay) in asked { world.input(.cancel(id), to: relay) }
    world.broadcast(.background)
    world.run(for: .seconds(5))
  }
}
