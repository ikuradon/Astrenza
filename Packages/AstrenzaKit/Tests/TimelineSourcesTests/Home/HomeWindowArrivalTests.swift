import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// What the sync stores while Home's window is read or a scan read runs (decision 0005, "Reads while the sync
/// stores"): no single-snapshot read; every batch is placed against the window when it is delivered, and the span's
/// counts are read again, never added to, so no post is lost, doubled or counted twice.
@MainActor
struct HomeWindowArrivalTests {
  private let bob = TestSigner(label: "window-arrival-bob")

  /// A world of 1,050 posts, the saved one with 850 above it: newest page 1050...951, span 950...701, lower stretch
  /// 700...201, at and below 200...101.
  private func spanWorld() -> (HomeWindowWorld, HomeSavedPosition) {
    let world = HomeWindowWorld()
    let all = world.notes(1...1_050)
    let saved = all[850]
    return (world, HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)))
  }

  // MARK: Batches between the reads

  /// Where the batch lands: newer than every post, inside the span, inside the lower stretch, or the deletion of a
  /// span post.
  enum Arrival: CaseIterable {
    case newest
    case inSpan
    case inLowerStretch
    case spanDeletion
  }

  /// A store that stores a batch right before its `trigger`-th timeline read (pages and counts, in the window's order:
  /// at and below, above, newest page, the span's total, its unread count).
  final class ScriptedStore: EventStore {
    var base: InMemoryStore
    let trigger: Int
    let batch: [Event]
    private var reads = 0

    init(base: InMemoryStore, trigger: Int, batch: [Event]) {
      self.base = base
      self.trigger = trigger
      self.batch = batch
    }

    private func read() {
      reads += 1
      if reads == trigger { _ = base.insert(batch.compactMap(VerifiedEvent.init(verifying:)), from: nil) }
    }

    func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult {
      base.insert(events, from: relay)
    }
    func events(matching filter: Filter) throws -> [Event] { base.events(matching: filter) }
    func event(id: EventID) throws -> Event? { base.event(id: id) }
    func relays(seen id: EventID) throws -> Set<RelayURL> { base.relays(seen: id) }
    func timelinePage(
      matching filter: Filter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
    ) throws -> [Event] {
      read()
      return base.timelinePage(
        matching: filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit)
    }
    func timelineCount(
      matching filter: Filter, between range: TimelineRange, newerThan marker: TimelineCursor?,
      unreadRange: UnreadRange?, cap: Int
    ) throws -> Int {
      read()
      return base.timelineCount(
        matching: filter, between: range, newerThan: marker, unreadRange: unreadRange, cap: cap)
    }
  }

  private func batch(_ arrival: Arrival, in world: HomeWindowWorld) -> [Event] {
    let alice = HomeWindowWorld.alice
    switch arrival {
    case .newest: return [alice.sign(createdAt: 2_000, kind: 1, content: "arrived newest")]
    case .inSpan: return [alice.sign(createdAt: 800, kind: 1, content: "arrived in the span")]
    case .inLowerStretch: return [alice.sign(createdAt: 500, kind: 1, content: "arrived below")]
    case .spanDeletion:
      let target = world.store.events(matching: Filter(kinds: [1], since: 900, until: 900))
      return [world.deletion(of: target, at: 2_001)]
    }
  }

  /// A batch stored before any of the window's reads (1), between its pages (2, 3), between its pages and its counts
  /// (4) or between its two counts (5), then delivered: once it applied and the span's counts were read again, every
  /// stored post is in exactly one place and the span's count is a fresh count. The `spanCountIncremental` mutant
  /// counts a span post stored between the pages and the counts twice (it does wherever the batch was stored before
  /// the counts; the position between the pages and the counts is the one each read order has).
  @Test(arguments: Array(1...5), Arrival.allCases)
  func aBatchBetweenTheReadsLosesAndDoublesNothing(trigger: Int, arrival: Arrival) throws {
    for mutant in [nil, HomeTimelineMutant.spanCountIncremental] {
      let (world, saved) = spanWorld()
      let events = batch(arrival, in: world)
      let scripted = ScriptedStore(base: world.store, trigger: trigger, batch: events)
      let (window, restore) = try HomeStoreReads.restoringWindow(scripted, authors: world.authors, saved: saved)
      world.store = scripted.base
      let source = HomeTimelineSource(authors: Set(world.authors), mutant: mutant)
      world.watch(source, mutant: mutant)
      world.answer(source)
      source.start(window)
      if let restore { source.restore(restore) }
      source.tick(now: 1)
      try world.deliver(events, to: source)
      source.tick(now: 2)
      source.tick(now: 3)
      let problems = try world.windowProblems(source)
      if mutant == nil {
        #expect(problems.isEmpty, "trigger \(trigger), \(arrival): \(problems)")
      } else if arrival == .inSpan, trigger == 4 {
        #expect(!problems.isEmpty, "the incremental count passed")
      }
    }
  }

  /// The same for a scan read: a batch stored between its page and its counts, delivered while the read is out or
  /// after it applied, loses and doubles nothing.
  @Test(arguments: [HomeLoadEnd.newer, .older], Arrival.allCases)
  func aBatchDuringAScanReadLosesAndDoublesNothing(end: HomeLoadEnd, arrival: Arrival) throws {
    let (world, saved) = spanWorld()
    let source = try world.open(saved: saved, answers: false)
    world.answer(source)
    var request: HomeScanRequest?
    source.scanLoadRequested = { request = $0 }
    source.loadGap(HomeTimelineSource.scanRowID, end: end)
    let events = batch(arrival, in: world)
    let scripted = ScriptedStore(base: world.store, trigger: 2, batch: events)
    let read = try HomeStoreReads.scan(scripted, authors: world.authors, request: try #require(request))
    world.store = scripted.base
    try world.deliver(events, to: source)
    source.tick(now: 2)
    source.scanLoaded(read)
    source.tick(now: 3)
    source.tick(now: 4)
    #expect(try world.windowProblems(source).isEmpty)
  }

  // MARK: Parking

  /// A post that lands in the span while a scan read of it is out waits for the read with the note its batch held for
  /// its quote card: whether the read already returned it (the batch was stored first) or not (stored after the read),
  /// it shows once, with its card's note (the `parkedDropped` mutant drops it when the read did not return it).
  @Test(arguments: [true, false], [nil, HomeTimelineMutant.parkedDropped])
  func aPostParkedDuringAScanReadShowsOnceWithItsCard(storedFirst: Bool, mutant: HomeTimelineMutant?) throws {
    let (world, saved) = spanWorld()
    let source = try world.open(saved: saved, mutant: mutant, answers: false)
    world.answer(source)
    var request: HomeScanRequest?
    source.scanLoadRequested = { request = $0 }
    source.loadGap(HomeTimelineSource.scanRowID, end: .newer)
    let quoted = bob.sign(createdAt: 10, kind: 1, content: "the quoted note")
    let post = HomeWindowWorld.alice.sign(createdAt: 900, kind: 1, tags: [["q", quoted.id.hex]], content: "quoting")
    let read: HomeScanRead
    if storedFirst {
      world.insert([quoted, post])
      read = try HomeStoreReads.scan(world.store, authors: world.authors, request: try #require(request))
      source.receive([quoted, post])
    } else {
      read = try HomeStoreReads.scan(world.store, authors: world.authors, request: try #require(request))
      world.insert([quoted, post])
      source.receive([quoted, post])
    }
    source.tick(now: 2)
    #expect(source.row(HomeTimelineSource.rowID(post.id)) == nil, "a parked post showed before its read")
    source.scanLoaded(read)
    source.tick(now: 3)
    let shown = source.rowIDs.filter { $0 == HomeTimelineSource.rowID(post.id) }
    if mutant == nil || storedFirst {
      #expect(shown.count == 1)
      guard case .note(let note) = source.post(HomeTimelineSource.rowID(post.id))?.card?.state else {
        Issue.record("the parked post's quote card has no note")
        return
      }
      #expect(note.text == "the quoted note")
      #expect(try world.windowProblems(source).isEmpty)
    } else {
      #expect(shown.isEmpty)
      #expect(try !world.windowProblems(source).isEmpty)
    }
  }

  // MARK: Span arrivals

  /// A post the sync stores in the span changes no row, and the span's count is read again (a batch with nothing else
  /// in it still asks); the `spanPostsAsLateInserts` mutant gives it a row while the span still counts it.
  @Test(arguments: [nil, HomeTimelineMutant.spanPostsAsLateInserts])
  func aPostInTheSpanGetsNoRowAndIsCounted(mutant: HomeTimelineMutant?) throws {
    let (world, saved) = spanWorld()
    let source = try world.open(saved: saved, mutant: mutant)
    var asked = 0
    let answer = source.spanCountsRequested
    source.spanCountsRequested = {
      asked += 1
      answer?($0)
    }
    let post = HomeWindowWorld.alice.sign(createdAt: 800, kind: 1, content: "arrived in the span")
    world.insert([post])
    try world.deliver([post], to: source)
    source.tick(now: 2)
    source.tick(now: 3)
    if mutant == nil {
      #expect(asked == 1)
      #expect(source.row(HomeTimelineSource.rowID(post.id)) == nil)
      #expect(source.materializer.shape.span?.total == 251)
      guard case .homeScan(let row) = source.row(HomeTimelineSource.scanRowID)?.content else {
        Issue.record("no scan row")
        return
      }
      #expect(row.count == 251)
      #expect(try world.windowProblems(source).isEmpty)
    } else {
      #expect(try !world.windowProblems(source).isEmpty)
    }
  }

  /// A deletion read as a batch's context (stored long before) does not touch the span; one the sync just stored
  /// does, and the span's count is read again.
  @Test func onlyAStoredDeletionTouchesTheSpan() throws {
    let (world, saved) = spanWorld()
    let target = world.store.events(matching: Filter(kinds: [1], since: 900, until: 900))
    let deletion = world.deletion(of: target, at: 1_200)
    world.insert([deletion])
    let source = try world.open(saved: saved)
    #expect(source.materializer.shape.span?.total == 249)
    var asked = 0
    let answer = source.spanCountsRequested
    source.spanCountsRequested = {
      asked += 1
      answer?($0)
    }
    let post = HomeWindowWorld.alice.sign(createdAt: 300, kind: 1, content: "below")
    world.insert([post])
    source.receive([post], context: [deletion])
    source.tick(now: 2)
    #expect(asked == 0)
    let other = world.store.events(matching: Filter(kinds: [1], since: 850, until: 850))
    let stored = world.deletion(of: other, at: 1_201)
    world.insert([stored])
    try world.deliver([stored], to: source)
    source.tick(now: 3)
    #expect(asked == 1)
    #expect(source.materializer.shape.span?.total == 248)
  }

  /// The span's last stored post deleted: its count reads 0, the stretches merge and the scan row leaves like a late
  /// removal (R11), with nothing between the stretches to show.
  @Test func theSpansLastPostDeletedMergesTheStretches() throws {
    let world = HomeWindowWorld()
    let all = world.notes(1...701)
    let saved = all[601]
    let source = try world.open(
      saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)))
    #expect(source.materializer.shape.span?.total == 1)
    let deletion = world.deletion(of: [all[100]], at: 800)
    world.insert([deletion])
    try world.deliver([deletion], to: source)
    source.tick(now: 2)
    source.tick(now: 3)
    #expect(source.materializer.shape.span == nil)
    #expect(source.row(HomeTimelineSource.scanRowID) == nil)
    #expect(try world.windowProblems(source).isEmpty)
  }
}
