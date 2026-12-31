import AstrenzaCore
import NostrKit
import RelayWorld
import StoreCore
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Home's list as the app feeds it: what was stored since the last frame and the sync's gaps go in, with a reader who
/// rests at the post that was the newest when it opened.
@MainActor
final class ShownHome {
  let source = HomeTimelineSource(
    authors: Set(SyncLongAbsenceScenarioTests.authors.map(\.publicKey)),
    host: HomeSourceHost(frames: NoFrames(), clock: { 0 }, pictureReady: { _, _ in false }, nameLineHeight: 22))
  /// What the last tap on a marker asked the sync for.
  private var asked: (row: TimelineRowID, load: GapFillRequest)?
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

  /// A tap on a marker, and its load until it ended.
  func tap(_ marker: TimelineRowID, in world: inout World) throws {
    source.loadGap(marker, end: .newer)
    world.syncInput(.fillGap(try #require(asked).load))
    try follow(&world, frames: 60)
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
  var isResting = false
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
