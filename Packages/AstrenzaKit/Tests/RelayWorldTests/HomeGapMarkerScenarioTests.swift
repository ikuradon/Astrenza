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
  fileprivate static let anHourRead: (World, cursor: Int64) = {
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

  fileprivate static func away(_ world: inout World, cursor: inout Int64, minutes: Int64) {
    world.syncInput(.background)
    world.broadcast(.background)
    world.run(for: .seconds(5))
    Absence.advance(&world, cursor: &cursor, minutes: minutes, step: 10)
  }
}

/// The same world with one person who is read from one relay only, which is gone since the app was left for three hours.
/// It was opened anew on Wi-Fi, filled what the others wrote, and was read for five minutes.
@MainActor
struct HomeGapOfOnePersonScenarioTests {
  typealias Absence = SyncLongAbsenceScenarioTests

  /// How the relay is gone.
  enum Gone: CaseIterable {
    case refuses, hangs, drops

    func set(_ isGone: Bool, in world: inout World) {
      switch self {
      case .refuses: world.setUnreachable(isGone, relay: relay)
      case .hangs: world.setHanging(isGone, relay: relay)
      case .drops: world.reconfigure(relay) { $0.dropAfterMessages = isGone ? 0 : nil }
      }
    }
  }

  nonisolated static let relay = Absence.relays[3]
  /// They post every four minutes.
  nonisolated static let person = 27

  /// The person is missing up to now, so a marker for hours stood above the newest post read at every return, between two
  /// posts beside which nothing was missing. In a new process nobody knows of a relay yet that it does not open.
  @Test(arguments: zip(Gone.allCases, [true, true, false]))
  func aRelayThatIsGoneMakesNoMarker(gone: Gone, relaunched: Bool) throws {
    var read = try Read(gone)
    #expect(read.home.markers.isEmpty)
    let last = try #require(read.home.source.rowIDs.first)
    try read.comeBack(afterMinutes: 10, relaunched: relaunched)
    let person = Absence.authors[Self.person].publicKey
    var (frames, unnamed): ([Int], [Int]) = ([], [])
    for frame in 0..<400 {
      // The first ten seconds as the list draws them, then ten minutes.
      try read.home.follow(&read.world, frames: 1, every: frame < 100 ? .milliseconds(100) : .seconds(2))
      if !read.home.markers.isEmpty { frames.append(frame) }
      let sync = try #require(read.world.sync)
      if !sync.unanswered.contains(person), sync.plan.unrouted[person] != .unreachable { unnamed.append(frame) }
    }
    #expect(frames.isEmpty, "a marker in \(frames.count) frames, first in \(frames.first ?? 0)")
    #expect(try #require(read.home.source.index(of: last)) > 0, "the others' new posts stand above the last one read")
    #expect(
      unnamed.isEmpty, "whose posts are missing is known all the same: \(unnamed.count) frames, \(unnamed.first ?? 0)")
  }

  /// The relay is back and has more than its newest pages bring: now there is something to load, from when the app was
  /// left first.
  @Test func whatTheRelayStillHasGetsAMarkerWhereTheirAbsenceBegan() throws {
    var read = try Read(.refuses)
    read.world.syncInput(.meteredPath(true))
    try read.comeBack(afterMinutes: 20)
    try read.home.follow(&read.world, frames: 100)
    #expect(read.home.markers.isEmpty)
    read.relayIsBack(.refuses, handsOut: 2)
    for _ in 0..<600 where read.home.markers.isEmpty {
      try read.home.follow(&read.world, frames: 1, every: .seconds(1))
    }
    let marker = try #require(read.home.markers.first)
    #expect(read.home.markers.count == 1)
    let times = try #require(read.home.times(of: marker))
    let leaving = read.left.first - 300...read.left.first
    #expect(leaving.contains(times.lowerBound))
    #expect(times.upperBound > read.left.again, "it goes on past the second absence")
    #expect(try #require(read.home.posts(around: marker)).overlaps(leaving))

    var taps = 0
    while let marker = read.home.markers.first, taps < 3 {
      taps += 1
      try read.tap(marker)
    }
    #expect(read.home.markers.isEmpty)
    #expect(Absence.notes(Self.person, from: read.left.first, to: read.cursor).allSatisfy(read.home.shows))
  }

  /// Everybody has a hole since the app was left again, and this person one since hours before: a marker for each, and
  /// each loads its own part.
  @Test func anOlderHoleKeepsAMarkerOfItsOwnBesideTheAbsence() throws {
    var read = try Read(.hangs)
    read.world.syncInput(.meteredPath(true))
    let last = try #require(read.home.source.rowIDs.first)
    read.relayIsBack(.hangs, handsOut: 5)
    try read.comeBack(afterMinutes: 3 * 60)
    try read.home.follow(&read.world, frames: 60)

    let markers = read.home.markers
    try #require(markers.count == 2)
    let (absence, older) = (markers[0], markers[1])
    #expect(read.home.source.index(of: last) == read.home.source.index(of: absence).map { $0 + 1 })
    let leaving = read.left.first - 300...read.left.first
    #expect(try #require(read.home.posts(around: older)).overlaps(leaving))
    let times = try markers.map { try #require(read.home.times(of: $0)) }
    #expect((read.left.again - 300...read.left.again).contains(times[0].lowerBound))
    #expect(leaving.contains(times[1].lowerBound))
    #expect(times[1].upperBound == times[0].lowerBound - 1)

    try read.tap(absence)
    #expect(read.home.markers == [older])
    #expect(read.home.times(of: older) == times[1])
    #expect(Absence.notes(Self.person, from: read.left.again, to: read.cursor).allSatisfy(read.home.shows))
    try read.tap(older)
    #expect(read.home.markers.isEmpty)
    #expect(Absence.notes(Self.person, from: read.left.first, to: read.cursor).allSatisfy(read.home.shows))
  }

  /// Home as it was read before the app is left for the second time.
  @MainActor
  private struct Read {
    var world: World
    var cursor: Int64
    var home: ShownHome
    /// When the app was left (Unix seconds).
    var left: (first: Int64, again: Int64)

    init(_ gone: Gone) throws {
      (world, cursor) = HomeGapMarkerScenarioTests.anHourRead
      let read = try #require(try ShownHome(world).source.rowIDs.first)
      left = (world.unixNow, 0)
      gone.set(true, in: &world)
      HomeGapMarkerScenarioTests.away(&world, cursor: &cursor, minutes: 3 * 60)
      world.startSync(try Self.setup(world), config: SyncConfig())
      world.syncInput(.meteredPath(false))
      home = try ShownHome(world, at: read)
      world.broadcast(.foreground)
      world.syncInput(.foreground)
      try home.follow(&world, frames: 100)
      Absence.advance(&world, cursor: &cursor, minutes: 5, step: 1)
      try home.follow(&world, frames: 1)
      home.readUp()
    }

    mutating func comeBack(afterMinutes minutes: Int64, relaunched: Bool = false) throws {
      left.again = world.unixNow
      let last = home.source.rowIDs.first
      HomeGapMarkerScenarioTests.away(&world, cursor: &cursor, minutes: minutes)
      if relaunched {
        world.startSync(try Self.setup(world), config: SyncConfig())
        world.syncInput(.meteredPath(false))
        home = try ShownHome(world, at: last)
      }
      world.broadcast(.foreground)
      world.syncInput(.foreground)
    }

    /// It hands out a few posts at a time.
    mutating func relayIsBack(_ gone: Gone, handsOut posts: Int) {
      gone.set(false, in: &world)
      world.reconfigure(relay) { $0.silentCap = posts }
    }

    mutating func tap(_ marker: TimelineRowID) throws {
      home.source.loadGap(marker, end: .newer)
      world.syncInput(.fillGap(try #require(home.asked).load))
      try home.follow(&world, frames: 60)
      home.loaded(world)
    }

    /// The person is read from the relay that is gone, and nobody else is.
    private static func setup(_ world: World) throws -> SyncSetup {
      var setup = Absence.setup(try world.storedCoverage())
      let person = Absence.authors[HomeGapOfOnePersonScenarioTests.person].publicKey
      for (author, route) in setup.routes {
        let relays = author == person ? [relay] : route.relays.filter { $0 != relay }
        setup.routes[author] = AuthorRoute(author: author, relays: relays, source: route.source)
      }
      return setup
    }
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

  func follow(_ world: inout World, frames: Int, every interval: Interval = .milliseconds(100)) throws {
    for _ in 0..<frames {
      world.run(for: interval)
      let fresh = try posts(world).filter { seen.insert($0.id).inserted }
      if !fresh.isEmpty { source.receive(fresh) }
      showGaps(world)
      frame += 0.1
      source.tick(now: frame)
    }
  }

  /// The reader goes up to the newest post.
  func readUp() {
    guard let newest = source.rowIDs.first else { return }
    reader.top = newest
    source.readingAnchor = TimelineAnchor(rowID: newest, offset: 0)
  }

  func shows(_ note: Event) -> Bool { source.index(of: HomeTimelineSource.rowID(note.id)) != nil }

  /// The time a marker names.
  func times(of marker: TimelineRowID) -> ClosedRange<Int64>? {
    guard case .homeGap(let gap) = source.row(marker)?.content else { return nil }
    return gap.range
  }

  /// From when the post below a marker is to when the one above it is.
  func posts(around marker: TimelineRowID) -> ClosedRange<Int64>? {
    guard let index = source.index(of: marker), index > 0, index + 1 < source.rowIDs.count,
      let below = source.post(source.rowIDs[index + 1])?.createdAt,
      let above = source.post(source.rowIDs[index - 1])?.createdAt, below <= above
    else { return nil }
    return below...above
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
