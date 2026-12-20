import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Rows stay in timeline order whenever a row's sort key changes while it stands where it was (decision 0002, "Gap
/// load"): the scan row sorts right above the lower stretch's upper read cursor, which no change moves past a shown
/// row, also while it waits to leave after the stretches merged; so a recount that merges the stretches, a scan read
/// and a top insert in the tick that applies a scan fill leave every row in order, and every post lands where its
/// order puts it. The `scanKeyPinnedAtTopEdge` mutant sorts the scan row at the top stretch's lower edge, keeps the
/// key it showed with while a fill waits, and settles it after the tick's top inserts.
@MainActor
struct HomeSortKeyChangeTests {
  /// A source opened at the saved post 100 of `world`, with `gaps` shown from the first tick and a hold.
  private func open(
    _ world: HomeWindowWorld, gaps: [ClosedRange<Int64>] = [], hold: FakeHold, mutant: HomeTimelineMutant?
  ) throws -> HomeTimelineSource {
    let saved = world.store.events(matching: Filter(kinds: [1], since: 100, until: 100))[0]
    let source = HomeTimelineSource(authors: Set(world.authors), mutant: mutant)
    world.watch(source, mutant: mutant)
    let (window, restore) = try HomeStoreReads.restoringWindow(
      world.store, authors: world.authors,
      saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)))
    world.answer(source)
    source.showGaps(gaps)
    source.start(window)
    if let restore { source.restore(restore) }
    source.growthHold = hold
    source.tick(now: 1)
    return source
  }

  /// The rows: a post by its second, a gap row as "gap", the scan row as "scan".
  private func labels(_ source: HomeTimelineSource) -> [String] {
    source.rowIDs.map { id in
      if id == HomeTimelineSource.scanRowID { return "scan" }
      if HomeGap.lowerBound(of: id) != nil { return "gap" }
      return source.order(id).map { "\($0.createdAt)" } ?? id.rawValue
    }
  }

  private func posts(_ upper: Int64, _ lower: Int64) -> [String] {
    stride(from: upper, through: lower, by: -1).map { "\($0)" }
  }

  /// The lower stretch 600...1 and the row that closes the window (the read below the saved post was cut).
  private var lower: [String] { posts(600, 1) + [HomeTimelineSource.gapRowID.rawValue] }

  private func note(_ second: Int64, _ content: String) -> Event {
    HomeWindowWorld.alice.sign(createdAt: second, kind: 1, content: content)
  }

  // MARK: A recount that merges the stretches, then a gap load

  /// Posts 1...600, 615 and 631...730 at the saved post 100: the newest page 730...631, the span of one post (615) and
  /// the lower stretch 600...1, the gap 601...635 shown clipped at the top stretch's lower edge, right above the scan
  /// row, every late change on screen. The span's post is deleted: its count reads 0, the stretches merge, and the scan
  /// row waits to leave (R11) right below the gap row, which now sorts at its oldest end. A tap on the gap loads 30
  /// posts at 601...630 (delivered oldest first); the load ends with no gap left, and the rows go off screen: both load
  /// rows leave, and every post is in order.
  @Test(arguments: [nil, HomeTimelineMutant.scanKeyPinnedAtTopEdge])
  func aGapLoadAfterARecountMergedTheStretchesLandsInOrder(mutant: HomeTimelineMutant?) throws {
    let world = HomeWindowWorld()
    let all = world.notes(Array(1...600) + [615] + Array(631...730))
    let hold = FakeHold()
    let source = try open(world, hold: hold, mutant: mutant)
    source.showGaps([601...635])
    source.tick(now: 2)
    #expect(labels(source) == posts(730, 631) + ["gap", "scan"] + lower)
    hold.onScreen = true

    let deletion = world.deletion(of: all.filter { $0.createdAt == 615 }, at: 900)
    world.insert([deletion])
    try world.deliver([deletion], to: source)
    source.tick(now: 3)
    source.tick(now: 4)
    #expect(source.materializer.shape.span == nil)
    #expect(labels(source) == posts(730, 631) + ["gap", "scan"] + lower, "a load row left on screen")

    var requests: [(TimelineRowID, ClosedRange<Int64>)] = []
    source.gapLoadRequested = { id, range, _ in requests.append((id, range)) }
    let gap = HomeGap.rowID(lowerBound: 601)
    source.loadGap(gap, end: .newer)
    #expect(requests.map(\.1) == [601...635])
    let loaded = (601...630).map { note(Int64($0), "loaded \($0)") }
    world.insert(loaded)
    try world.deliver(loaded, to: source)
    source.tick(now: 5)
    source.gapLoadEnded(gap, failure: nil, gaps: [])
    hold.onScreen = false
    source.tick(now: 6)
    source.tick(now: 7)

    let problems = try world.windowProblems(source)
    guard mutant == nil else {
      #expect(labels(source) != posts(730, 601) + lower || !problems.isEmpty, "the mutant kept the rows in order")
      return
    }
    #expect(labels(source) == posts(730, 601) + lower)
    #expect(problems.isEmpty, "\(problems)")
  }

  // MARK: A top insert in the tick that applies a scan fill

  /// Posts 1...830, the author's deletion of 730...830 at the saved post 100: no post of the newest page (830...731)
  /// shows, the span is 730...601 and the lower stretch 600...1. A newer-end tap loads 730...631 (729...631 show); a new
  /// post at 730, stored and delivered after the read returned and before the tick that applies it (or before the
  /// momentum that held the fill ended), is a top insert. It lands above the page, the scan row below the page.
  @Test(arguments: [false, true], [nil, HomeTimelineMutant.scanKeyPinnedAtTopEdge])
  func aTopInsertInTheScanFillsTickLandsAboveThePage(held: Bool, mutant: HomeTimelineMutant?) throws {
    let world = HomeWindowWorld()
    let all = world.notes(1...830)
    world.insert([world.deletion(of: all.filter { $0.createdAt >= 730 }, at: 900)])
    let hold = FakeHold()
    let source = try open(world, hold: hold, mutant: mutant)
    #expect(labels(source) == ["scan"] + lower)
    hold.decelerating = held
    try expectTopInsertLands(
      source, in: world, hold: hold, mutant: mutant,
      landing: (post: note(730, "arrived after the read"), rows: posts(730, 631) + ["scan"] + lower))
  }

  /// The same with a page that empties the span: posts 1...730, the author's deletion of 616...730, the gap 601...635
  /// clipped at the top stretch's lower edge. The newer-end tap loads 630...601 (615...601 show) and the stretches
  /// merge; a new post at 625 delivered before the fill applies is a top insert and lands above the page, the gap row
  /// below the page at its oldest end, and the scan row leaves.
  @Test(arguments: [false, true], [nil, HomeTimelineMutant.scanKeyPinnedAtTopEdge])
  func aTopInsertInAMergingScanFillsTickLandsAboveThePage(held: Bool, mutant: HomeTimelineMutant?) throws {
    let world = HomeWindowWorld()
    let all = world.notes(1...730)
    world.insert([world.deletion(of: all.filter { $0.createdAt >= 616 }, at: 900)])
    let hold = FakeHold()
    let source = try open(world, gaps: [601...635], hold: hold, mutant: mutant)
    #expect(labels(source) == ["gap", "scan"] + lower)
    hold.decelerating = held
    try expectTopInsertLands(
      source, in: world, hold: hold, mutant: mutant,
      landing: (post: note(625, "arrived after the read"), rows: ["625"] + posts(615, 601) + ["gap"] + lower))
  }

  /// Taps the scan row's newer end, with the momentum `hold` has when called holding the fill for a tick, then delivers
  /// the landing post before the tick that applies the fill and expects the landing rows.
  private func expectTopInsertLands(
    _ source: HomeTimelineSource, in world: HomeWindowWorld, hold: FakeHold,
    mutant: HomeTimelineMutant?, landing: (post: Event, rows: [String])
  ) throws {
    let held = hold.decelerating
    let (post, expected) = landing
    source.tick(now: 2)
    source.loadGap(HomeTimelineSource.scanRowID, end: .newer)
    if held { source.tick(now: 3) }
    world.insert([post])
    try world.deliver([post], to: source)
    hold.decelerating = false
    source.tick(now: 4)
    source.tick(now: 5)
    let problems = try world.windowProblems(source)
    guard mutant == nil else {
      #expect(labels(source) != expected || !problems.isEmpty, "the mutant kept the rows in order")
      return
    }
    #expect(labels(source) == expected)
    #expect(problems.isEmpty, "\(problems)")
  }
}
