import AstrenzaCore
import NostrKit
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Home after three hours away on mobile data, where the app fills nothing by itself: the list as the reader sees it,
/// fed from the world's store and sync as the app feeds it.
@MainActor
struct HomeGapMarkerScenarioTests {
  typealias Absence = SyncLongAbsenceScenarioTests

  /// The gap begins a minute before the app left, among the posts read last: its marker stood on the screen of whoever
  /// came back to them, where nothing goes in, and was never seen.
  @Test(arguments: [false, true])
  func theMarkerStandsRightAboveTheLastPostReadAndItsTapFills(relaunched: Bool) throws {
    var (world, cursor) = Self.anHourRead
    var home = try ShownHome(world)
    let read = try #require(home.source.rowIDs.first)
    let left = world.unixNow
    Self.away(&world, cursor: &cursor, minutes: 3 * 60)
    if relaunched {
      world.startSync(Absence.setup(try world.storedCoverage()), config: SyncConfig())
      world.syncInput(.meteredPath(true))
      home = try ShownHome(world, at: read)
    }
    world.broadcast(.foreground)
    world.syncInput(.foreground)
    try home.follow(&world, frames: 15)

    let marker = try #require(home.markers.first)
    #expect(home.markers.count == 1)
    #expect(home.source.index(of: read) == home.source.index(of: marker).map { $0 + 1 })
    let missed = Absence.authors.indices.flatMap { Absence.notes($0, from: left, to: cursor) }
    let isShown = { (note: Event) in home.source.index(of: HomeTimelineSource.rowID(note.id)) != nil }
    #expect(!missed.allSatisfy(isShown), "three hours are more than the newest pages")

    var taps = 0
    while let marker = home.markers.first, taps < 10 {
      taps += 1
      home.source.loadGap(marker, end: .newer)
      world.syncInput(.fillGap(try #require(home.asked).load))
      try home.follow(&world, frames: 25)
      home.loaded(world)
    }
    #expect(home.markers.isEmpty)
    #expect(missed.allSatisfy(isShown), "after \(taps) taps")
  }

  /// What the relays are still being asked for is not missing yet, and ten minutes are within the newest pages.
  @Test(arguments: [1, 4])
  func aShortAbsenceShowsNoMarkerAlsoWhileRelaysAreAsked(answering: Int) throws {
    var (world, cursor) = Self.anHourRead
    let home = try ShownHome(world)
    let before = home.source.rowIDs.count
    Self.away(&world, cursor: &cursor, minutes: 10)
    for relay in Absence.relays.dropFirst(answering) { world.reconfigure(relay) { $0.neverAnswer = true } }
    world.broadcast(.foreground)
    world.syncInput(.foreground)
    for _ in 0..<10 {
      try home.follow(&world, frames: 1)
      #expect(home.markers.isEmpty)
    }
    #expect(world.sync?.isResuming == (answering < Absence.relays.count))
    #expect(home.source.rowIDs.count > before)
  }

  /// The world after an hour read live on mobile data, and up to when the authors posted. Made once: signing thirteen
  /// hours of notes takes longer than all the rest.
  private static let anHourRead: (World, cursor: Int64) = {
    let config = SyncConfig()
    var world = Absence.world()
    world.broadcast(.foreground)
    world.startSync(Absence.setup(CoverageSnapshot(kinds: config.kinds)), config: config)
    world.syncInput(.meteredPath(true))
    world.run(for: .seconds(120))
    var cursor = World.epoch - 30
    Absence.advance(&world, cursor: &cursor, minutes: 60, step: 1)
    return (world, cursor)
  }()

  private static func away(_ world: inout World, cursor: inout Int64, minutes: Int64) {
    world.syncInput(.background)
    world.broadcast(.background)
    world.run(for: .seconds(5))
    Absence.advance(&world, cursor: &cursor, minutes: minutes, step: 10)
  }
}

/// Home's list as the app feeds it: what was stored since the last frame and the sync's gaps go in, with a reader who
/// rests at the post that was the newest when it opened.
@MainActor
private final class ShownHome {
  let source = HomeTimelineSource(
    authors: Set(SyncLongAbsenceScenarioTests.authors.map(\.publicKey)),
    host: HomeSourceHost(frames: NoFrames(), clock: { 0 }, pictureReady: { _, _ in false }, nameLineHeight: 22))
  /// What the last tap on a marker asked the sync for.
  private(set) var asked: (row: TimelineRowID, load: GapFillRequest)?
  private let reader = Reader()
  private var seen: Set<EventID> = []
  private var frame = 1.0

  var markers: [TimelineRowID] { source.rowIDs.filter { HomeGap.lowerBound(of: $0) != nil } }

  /// Opened for the first time, or at the post read last.
  init(_ world: World, at read: TimelineRowID? = nil) throws {
    let page = try HomeStoreReads.firstPage(
      world.store, authors: SyncLongAbsenceScenarioTests.authors.map(\.publicKey))
    seen = Set(try posts(world).map(\.id))
    source.gapLoadRequested = { [weak self] in self?.asked = ($0, GapFillRequest($1, end: $2)) }
    showGaps(world)
    source.start(page.events, context: page.context, cut: page.cut)
    if let read, let post = source.post(read) {
      source.restore(HomeRestore(saved: HomeSavedPosition(post: post.id, offset: 0, marker: post.order)))
    }
    source.tick(now: frame)
    (reader.source, reader.top) = (source, source.rowIDs.first)
    source.growthHold = reader
  }

  func follow(_ world: inout World, frames: Int) throws {
    for _ in 0..<frames {
      world.run(for: .milliseconds(100))
      let fresh = try posts(world).filter { seen.insert($0.id).inserted }
      if !fresh.isEmpty { source.receive(fresh) }
      showGaps(world)
      frame += 0.1
      source.tick(now: frame)
    }
  }

  /// The load the last tap asked for ended.
  func loaded(_ world: World) {
    guard let asked, let sync = world.sync else { return }
    source.gapLoadEnded(asked.row, failure: nil, gaps: sync.shownGaps(unixNow: world.unixNow).rows)
    frame += 0.1
    source.tick(now: frame)
  }

  private func posts(_ world: World) throws -> [Event] {
    try world.store.events(
      matching: Filter(authors: SyncLongAbsenceScenarioTests.authors.map(\.publicKey), kinds: [1, 6]))
  }

  private func showGaps(_ world: World) {
    guard let sync = world.sync else { return }
    let report = sync.shownGaps(unixNow: world.unixNow)
    source.showGaps(
      report.rows, unreachable: report.unreachableRanges, reached: sync.reachedRows(of: report),
      jumps: sync.jumps(in: report))
  }
}

@MainActor
private final class NoFrames: TimelineFrameDriver {
  func start(_ tick: @escaping @MainActor (Double) -> Void) {}
  func stop() {}
}

/// Somebody whose screen begins with one post and shows seven more below it.
@MainActor
private final class Reader: TimelineGrowthHold {
  weak var source: HomeTimelineSource?
  var top: TimelineRowID?

  func pollMomentum() -> GrowthHoldRelease? { nil }
  func holds(_ id: TimelineRowID) -> Bool { false }
  func holdsStructure() -> Bool { false }
  var releasesPerFrame: Bool { false }
  var scrollState: GrowthHoldScrollState { GrowthHoldScrollState(decelerating: false, tracking: false) }
  func isOnScreen(_ position: TimelineLatePosition) -> Bool {
    guard let source, let top = top.flatMap(source.index), let row = position.rowID.flatMap(source.index)
    else { return false }
    return (top..<(top + 8)).contains(row)
  }
  func stopMomentum() {}
  func resolveWindow() -> TimelineResolveWindow? { nil }
  func screens(to row: TimelineRowID) -> Double? { nil }
  var isFollowing: Bool { false }
}
