import AstrenzaCore
import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The end of Home (decision 0002, "End slices"): near the last row the next stored page loads, then the next slice of
/// time is asked from the relays, by itself, and the end row says what is going on.
@MainActor @Suite(.hangCap)
struct HomeEndTests {
  /// The end's floor starts a day below the post the list opens at.
  static let newest: Int64 = 1_000_000
  static let floor = newest - HomeStoreReads.belowReach
  static let homeFloor = newest - 50_000

  /// A Home list that loads older posts from its store at once, and its slices when the test answers them.
  @MainActor
  final class List {
    let world = HomeWindowWorld()
    let source: HomeTimelineSource
    let hold = FakeHold()
    private(set) var asked: [EndSliceRequest] = []
    private(set) var reads: [HomeOlderRequest] = []
    private(set) var batches: [TimelineApplyBatch] = []
    /// Set: the next store read fails.
    var readFails = false
    private var now = 1.0
    private var conditions = HomeEndConditions()

    init(_ seconds: [Int64]) throws {
      world.notes(seconds)
      source = HomeTimelineSource(authors: Set(world.authors))
      source.loadsOlderPosts(
        read: { [unowned self] in read($0) }, ask: { [unowned self] in asked.append($0) })
      source.addApplyObserver { [unowned self] in batches.append($0) }
      (conditions.started, conditions.homeFloor, conditions.costly) = (true, HomeEndTests.homeFloor, false)
      source.setEndConditions(conditions)
      source.start(try HomeStoreReads.restoringWindow(world.store, authors: world.authors, saved: nil).0)
      source.growthHold = hold
      hold.distance = 10
      tick()
    }

    private func read(_ request: HomeOlderRequest) {
      reads.append(request)
      do {
        if readFails { throw CancellationError() }
        source.olderLoaded(
          try HomeStoreReads.older(world.store, authors: world.authors, request: request) { _ in false }, for: request)
      } catch {
        source.olderFailed("The store failed", for: request)
      }
    }

    func set(_ change: (inout HomeEndConditions) -> Void) {
      change(&conditions)
      source.setEndConditions(conditions)
    }

    func tick(after seconds: Double = 1.0 / 60) {
      now += seconds
      source.tick(now: now)
    }

    func ticks(_ count: Int) { for _ in 0..<count { tick() } }

    /// The last slice asked ends with `posts` stored, the relays asked down to its lower end.
    func answer(
      _ outcome: EndSliceOutcome = .answered(holes: false, cut: false), posts seconds: [Int64] = []
    ) throws {
      let request = try #require(asked.last)
      let lower = request.through - request.span
      let stored = world.notes(seconds)
      if !stored.isEmpty { try world.deliver(stored, to: source) }
      var asked: Int64?
      if case .answered = outcome { asked = lower }
      source.olderSliceEnded(
        EndSliceResult(
          slice: lower...(request.through - 1), outcome: outcome, askedDownTo: asked, sent: true, posts: seconds.count),
        for: request)
    }

    var end: TimelineEnd? {
      guard case .end(let end) = source.row(HomeTimelineSource.gapRowID)?.content else { return nil }
      return end
    }

    /// Where the gap rows stand among the rows.
    var gapPlaces: [Int] { source.rowIDs.indices.filter { HomeGap.lowerBound(of: source.rowIDs[$0]) != nil } }

    /// The gap rows and the end row, in order.
    var loadRows: [TimelineRowID] {
      source.rowIDs.filter { $0 == HomeTimelineSource.gapRowID || HomeGap.lowerBound(of: $0) != nil }
    }

    /// The seconds of the posts shown, newest first.
    var posts: [Int64] { source.rowIDs.compactMap { source.post($0)?.createdAt } }
  }

  @Test func theNextStoredPageLoadsNearTheEndAndLandsAboveTheEndRow() throws {
    let count = HomeStoreReads.pageLimit + 50
    let list = try List((0..<Int64(count)).map { Self.newest - $0 })
    let first = list.posts.count
    try #require(first < count)
    list.ticks(3)
    #expect(list.reads.isEmpty, "the reader is far from the end")
    list.hold.distance = 2
    list.ticks(4)
    #expect(list.posts == (0..<Int64(count)).map { Self.newest - $0 })
    #expect(list.source.rowIDs.last == HomeTimelineSource.gapRowID)
    #expect(list.batches.last { !$0.insertedIDs.isEmpty }?.filledGaps == [HomeTimelineSource.gapRowID])
  }

  @Test func theRelaysAreAskedWhenTheStoreHasNothingLeftAndItGoesOn() throws {
    let list = try List([Self.newest])
    list.hold.distance = 0
    list.ticks(4)
    #expect(list.asked.map(\.through) == [Self.homeFloor])
    let span = try #require(list.asked.first).span
    #expect(list.end == .loading)
    let found = Self.homeFloor - 10
    try list.answer(posts: [found])
    list.ticks(6)
    #expect(list.posts == [Self.newest, found])
    #expect(list.asked.map(\.through) == [Self.homeFloor, Self.homeFloor - span - 1])
  }

  /// The store holds an old post of one author (a visited profile's): shown early, it would stand where every other
  /// author's posts are missing.
  @Test func anOldStoredPostWaitsUntilTheEndCameDownToIt() throws {
    let old = Self.floor - 3_600
    let list = try List([Self.newest, old])
    list.hold.distance = 0
    list.ticks(4)
    #expect(list.posts == [Self.newest])
    while (list.asked.last.map { $0.through - $0.span } ?? .max) > old {
      let before = list.asked.count
      try list.answer()
      list.ticks(6)
      try #require(list.asked.count == before + 1 || list.posts.contains(old), "the end stopped early")
      if list.asked.count == before { break }
    }
    try list.answer()
    list.ticks(6)
    #expect(list.posts == [Self.newest, old])
  }

  /// The relays answered days for every author: what the store holds of them shows without asking, offline too.
  @Test func offlineTheStoredPostsShowDownToWhereTheRelaysAnswered() throws {
    let stored = (0..<96).map { Self.newest - Int64($0) * 3_600 }
    let list = try List(stored)
    list.set {
      $0.homeFloor = Self.newest - 4 * 86_400
      $0.pathAvailable = false
    }
    list.hold.distance = 0
    list.ticks(10)
    #expect(list.posts == stored)
  }

  /// The sync answers a slice it may not send for on mobile data by saying so; the end then waits for a tap.
  @Test func onMobileDataOlderPostsWaitForATap() throws {
    let list = try List([Self.newest])
    list.set { $0.costly = true }
    list.hold.distance = 0
    list.ticks(4)
    try list.answer(.waiting(.mobileData))
    list.ticks(4)
    #expect(list.asked.map(\.tapped) == [false])
    #expect(list.end == .more)
    list.source.loadGap(HomeTimelineSource.gapRowID)
    list.ticks(2)
    #expect(list.asked.map(\.tapped) == [false, true])
    #expect(list.end == .loading)
    // It goes on until the tap brought its posts, then asks like before it.
    try list.answer(posts: [Self.homeFloor - 1])
    list.ticks(6)
    try list.answer(posts: (0..<Int64(HomeEndState.tapPosts)).map { Self.homeFloor - 5_000 - $0 })
    list.ticks(6)
    #expect(list.asked.map(\.tapped) == [false, true, true, false])
  }

  /// Off mobile data the end goes on by itself.
  @Test func leavingMobileDataGoesOnByItself() throws {
    let list = try List([Self.newest])
    list.set { $0.costly = true }
    list.hold.distance = 0
    list.ticks(4)
    try list.answer(.waiting(.mobileData))
    list.ticks(4)
    list.set { $0.costly = false }
    list.ticks(2)
    #expect(list.asked.count == 2)
  }

  @Test func aFailedSliceSaysWhyAndATapTriesAgain() throws {
    let list = try List([Self.newest])
    list.hold.distance = 0
    list.ticks(4)
    try list.answer(.failed(.timeLimit))
    list.ticks(4)
    #expect(list.end == .failed(HomeGapReason.text(.timeLimit)))
    #expect(list.asked.count == 1, "a failed end asks nothing by itself")
    list.source.loadGap(HomeTimelineSource.gapRowID)
    list.ticks(2)
    #expect(list.asked.map(\.through) == [Self.homeFloor, Self.homeFloor])
  }

  @Test func aFailedStoreReadSaysWhyAndATapTriesAgain() throws {
    let count = Int64(HomeStoreReads.pageLimit + 5)
    let list = try List((0..<count).map { Self.newest - $0 })
    list.readFails = true
    list.hold.distance = 0
    list.ticks(4)
    #expect(list.end == .failed("The store failed"))
    #expect(list.reads.count == 1)
    list.readFails = false
    list.source.loadGap(HomeTimelineSource.gapRowID)
    list.ticks(4)
    #expect(list.posts.count == Int(count))
  }

  /// One relay that never answers does not keep the others' posts from showing.
  @Test func aSlowSlicesPostsShowBeforeItEnds() throws {
    let list = try List([Self.newest])
    list.hold.distance = 0
    list.ticks(4)
    let found = Self.homeFloor - 10
    try list.world.deliver(list.world.notes([found]), to: list.source)
    list.tick(after: HomeEndState.slicePatience)
    list.ticks(4)
    #expect(list.posts == [Self.newest, found])
    #expect(list.asked.count == 1, "the next slice waits for this one")
  }

  /// A followed author's first posts reach a list that opened empty.
  @Test func anEmptyListFillsFromItsSlices() throws {
    let list = try List([])
    list.hold.distance = 0
    list.ticks(3)
    #expect(list.asked.map(\.through) == [Self.homeFloor])
    try list.answer(posts: [Self.homeFloor - 5])
    list.ticks(4)
    #expect(list.posts == [Self.homeFloor - 5])
  }
}
