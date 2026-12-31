import Foundation
import HomeTimeline
import NostrKit
import RelayCore
import ResolverCore
import StoreCore
import SyncCore
import Synchronization
import Testing
import TimelineRows

@testable import TimelineSources

private typealias Fix = HomeFixtures

/// A timeline with a condition (docs/spec.md, "Timelines"): Home's list with fewer rows. What it shows, counts and marks
/// is always about the posts that fit.
@MainActor @Suite(.hangCap)
struct HomeNarrowTests {
  static let alice = HomeFixtures.key(1)
  static let stranger = HomeFixtures.key(9)
  static let newest: Int64 = 1_000_000

  static func text(_ second: Int64) -> Event { Fix.event(alice, second, content: "words \(second)") }
  static func picture(_ second: Int64, by author: PublicKey = alice) -> Event {
    Fix.event(author, second, content: "https://example.com/\(second).jpg")
  }
  static func repost(_ second: Int64, of post: Event) -> Event {
    Fix.event(alice, second, kind: 6, tags: [["e", post.id.hex]])
  }

  /// Stored events nobody signed: a sparse list walks over hundreds.
  final class Events: EventStore, Sendable {
    private let byID = Mutex<[EventID: Event]>([:])
    private let seen = Mutex<[EventID: Set<RelayURL>]>([:])
    /// What a relay sent for the search of the timeline.
    let found = Mutex<Set<EventID>>([])
    /// The events read from it so far.
    let handedOut = Mutex(0)

    func add(_ events: [Event], from relay: RelayURL? = nil) {
      byID.withLock { for event in events { $0[event.id] = event } }
      if let relay { seen.withLock { for event in events { $0[event.id, default: []].insert(relay) } } }
    }
    func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult { InsertResult() }
    func event(id: EventID) throws -> Event? { byID.withLock { $0[id] } }
    func relays(seen id: EventID) throws -> Set<RelayURL> { seen.withLock { $0[id] ?? [] } }
    func sent(_ ids: [EventID], as sent: SentFilter) throws -> Set<EventID> {
      let notes = found.withLock(\.self)
      return Set(
        try ids.filter {
          try !relays(seen: $0).isDisjoint(with: sent.relays) && (sent.search == nil || notes.contains($0))
        })
    }
    func events(matching filter: Filter) throws -> [Event] {
      let found = byID.withLock { $0.values.filter(filter.matches) }.sorted { $0.homeOrder < $1.homeOrder }
      let page = Array(found.prefix(filter.limit ?? .max))
      handedOut.withLock { $0 += page.count }
      return page
    }
  }

  @MainActor
  final class Lookups: HomeResolverFeed {
    var wanted: [PostName] = []
    func send(_ input: ResolveScheduler.Input) { send(input, noteHints: [:]) }
    func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints]) {
      guard case .window(let visible, let ahead) = input else { return }
      wanted = (visible + ahead).compactMap { if case .note(let id) = $0 { id } else { nil } }
    }
  }

  /// The list of Alice's posts, wired to a store as the app wires it.
  @MainActor
  final class List {
    let store = Events()
    let feed: HomeFeed
    let source: HomeTimelineSource
    let hold = FakeHold()
    private(set) var asked: [EndSliceRequest] = []
    private var reads: [Task<Void, Never>] = []
    private var now = 1.0

    init(
      _ events: [Event], condition: HomeCondition? = HomeCondition(.media), hashtag: String? = nil,
      subject other: TimelineSubject? = nil, from relay: RelayURL? = nil, mutes: MuteRules = .none,
      spam: SpamRules? = nil, saved: HomeSavedPosition? = nil,
      gaps: [ClosedRange<Int64>] = [], reached: [ClosedRange<Int64>]? = nil,
      homeFloor: Int64 = HomeNarrowTests.newest - 90_000
    ) async throws {
      store.add(events, from: relay)
      let subject = other ?? hashtag.map(TimelineSubject.hashtag)
      let account = subject == nil ? nil : alice
      feed = HomeFeed(
        store: store, authors: subject == nil ? [alice] : [], account: account, mutes: mutes, condition: condition,
        subject: subject, spam: spam, positions: MemoryHomePosition(saved))
      source = HomeTimelineSource(
        authors: subject == nil ? [alice] : nil, account: account, mutes: mutes, host: .manual())
      if condition != nil || subject != nil { source.narrows() }
      if let subject { source.isAbout(subject) }
      connect()
      var conditions = HomeEndConditions()
      (conditions.started, conditions.homeFloor, conditions.costly) = (true, homeFloor, false)
      source.setEndConditions(conditions)
      source.showGaps(gaps, reached: reached)
      hold.distance = 10
      source.growthHold = hold
      let opening = try await feed.restoringWindow(limit: subject == nil ? nil : homeFloor)
      source.start(opening.window)
      if let restore = opening.restore { source.restore(restore) }
      tick()
    }

    private func connect() {
      source.loadsOlderPosts(
        read: { [unowned self] request in
          read { self.source.olderLoaded(try await self.feed.older(request), for: request) }
        }, ask: { [unowned self] in asked.append($0) })
      source.scanLoadRequested = { [unowned self] request in
        read { self.source.scanLoaded(try await self.feed.scan(request)) }
      }
      source.spanCountsRequested = { [unowned self] request in
        read { self.source.spanCounted(try await self.feed.spanCounts(request), for: request) }
      }
      source.rangeCountRequested = { [unowned self] request in
        read { self.source.rangeCounted(try await self.feed.rangeCount(request), for: request) }
      }
    }

    private func read(_ work: @escaping @MainActor () async throws -> Void) {
      reads.append(Task { try? await work() })
    }

    func tick(after seconds: Double = 1.0 / 60) {
      now += seconds
      source.tick(now: now)
    }

    /// Ticks until no store read runs.
    func settle() async {
      for _ in 0..<3 {
        tick()
        while let read = reads.first {
          await read.value
          reads.removeFirst()
          tick()
        }
      }
    }

    /// A batch the sync stored, as the app hands it over.
    func deliver(_ events: [Event], from relay: RelayURL? = nil) async throws {
      store.add(events, from: relay)
      source.receive(try await feed.judged(events))
      await settle()
    }

    /// The last slice asked brings `events`.
    func answer(_ events: [Event] = []) async throws {
      let request = try #require(asked.last)
      if !events.isEmpty { try await deliver(events) }
      let lower = request.through - request.span
      source.olderSliceEnded(
        EndSliceResult(
          slice: lower...request.through, outcome: .answered(holes: false, cut: false), askedDownTo: lower, sent: true,
          posts: events.count), for: request)
      await settle()
    }

    /// The seconds of the posts shown, newest first.
    var posts: [Int64] { source.rowIDs.compactMap { source.post($0)?.createdAt } }
    var end: TimelineEnd? {
      if case .end(let end) = source.row(HomeTimelineSource.gapRowID)?.content { end } else { nil }
    }
    var gaps: [ClosedRange<Int64>] {
      source.rows.compactMap { if case .homeGap(let gap) = $0.content { gap.range } else { nil } }
    }
  }

  // MARK: What shows

  /// The few pictures stand among hundreds of other posts, more than one read of the store takes.
  @Test func theStoreIsReadOnUntilThePostsThatFitAreFound() async throws {
    let words = (0..<500).map { Self.text(Self.newest - Int64($0) * 2) }
    let fitting = [1, 451, 901].map { Self.picture(Self.newest - $0) }
    let list = try await List(words + fitting)
    #expect(list.posts == fitting.map(\.createdAt))
    #expect(list.asked.isEmpty)
  }

  /// The store holds a visited profile's old picture: shown early, it would stand where everyone else's are missing.
  @Test func anOldPictureWaitsUntilTheEndCameDownToIt() async throws {
    let old = Self.picture(Self.newest - 200_000)
    let list = try await List([Self.text(Self.newest), Self.picture(Self.newest - 10), old])
    list.hold.distance = 0
    await list.settle()
    #expect(list.posts == [Self.newest - 10])
  }

  @Test func ofWhatArrivesOnlyThePostsThatFitShowAndCount() async throws {
    let list = try await List([Self.text(Self.newest), Self.picture(Self.newest - 10)])
    let deleted = Self.picture(Self.newest + 5)
    try await list.deliver([Self.text(Self.newest + 1), Self.picture(Self.newest + 2), deleted])
    try await list.deliver([Self.text(Self.newest + 9), Fix.deletion(Self.alice, Self.newest + 9, of: [deleted.id])])
    #expect(list.posts == [Self.newest + 2, Self.newest - 10])
    #expect(list.source.unreadCount == 1)
  }

  // MARK: Left and come back to

  /// Opened where it was left, far below the newest: the row between says how many pictures are missing, not how many
  /// posts, and the pill counts the same ones.
  @Test func itOpensWhereItWasLeftAndCountsOnlyWhatFits() async throws {
    let saved = Self.picture(Self.newest - 50_000)
    let above = (1...700).flatMap { index -> [Event] in
      let second = saved.createdAt + Int64(index) * 10
      return [Self.picture(second), Self.text(second + 1)]
    }
    let place = HomeSavedPosition(post: saved.id, offset: 0, marker: saved.homeOrder)
    let list = try await List([saved] + above, saved: place)
    #expect(list.posts.contains(saved.createdAt))
    #expect(list.source.unreadCount == 700)
    let scan = try #require(list.source.materializer.shape.span?.total)
    #expect(scan + list.posts.count == 701)
    while list.source.materializer.shape.span != nil {
      list.source.loadGap(HomeTimelineSource.scanRowID, end: .newer)
      await list.settle()
      #expect((list.source.materializer.shape.span?.total ?? 0) + list.posts.count == 701)
    }
    #expect(list.source.unreadCount == 700)
    #expect(list.posts == list.posts.sorted(by: >))
  }

  // MARK: Reposts

  @Test func aRepostShowsOnceItsPostIsStoredAndFits() async throws {
    let (fitting, other) = (Self.picture(50, by: Self.stranger), Fix.event(Self.stranger, 60, content: "words"))
    let reposts = [Self.repost(Self.newest - 5, of: fitting), Self.repost(Self.newest - 6, of: other)]
    let list = try await List([Self.text(Self.newest), Self.picture(Self.newest - 10)] + reposts)
    let lookups = Lookups()
    list.source.resolverFeed = lookups
    let rows = TimelineResolveWindow(visible: list.source.rowIDs, ahead: [])
    list.hold.window = rows
    list.tick()
    #expect(list.posts == [Self.newest - 10])
    #expect(Set(lookups.wanted) == [fitting.postName, other.postName])
    try await list.deliver([other])
    try await list.deliver([fitting])
    #expect(list.posts == [Self.newest - 5, Self.newest - 10])
    #expect(!lookups.wanted.contains(other.postName), "a post that does not fit was asked for again")
  }

  // MARK: The end

  /// The relays bring posts, but none that fits: after five slices the list waits for a tap, which goes on as far again.
  @Test func fiveSlicesWithoutAPostThatFitsWaitForATap() async throws {
    let list = try await List([Self.picture(Self.newest)])
    list.hold.distance = 0
    await list.settle()
    for round in 1...5 {
      #expect(list.asked.count == round)
      #expect(list.end == .loading)
      let request = try #require(list.asked.last)
      try await list.answer((0..<60).map { Self.text(request.through - $0) })
    }
    #expect(list.asked.count == 5)
    #expect(list.end?.isTappable == true)
    list.source.loadGap(HomeTimelineSource.gapRowID, end: .newer)
    await list.settle()
    try await list.answer()
    #expect(list.asked.count == 7, "one tap asked for one slice only")
    let request = try #require(list.asked.last)
    try await list.answer([Self.picture(request.through - 1)])
    #expect(list.posts == [Self.newest, request.through - 1])
  }

  // MARK: Gaps

  /// A tap loads what is missing in both gaps, and what it brings between them leaves them one row until it ended.
  @Test func aLoadOfTwoGapsStaysOneRow() async throws {
    let gaps: [ClosedRange<Int64>] = [
      (Self.newest - 900)...(Self.newest - 800), (Self.newest - 500)...(Self.newest - 400),
    ]
    let list = try await List([Self.picture(Self.newest), Self.picture(Self.newest - 1_000)], gaps: gaps)
    var loaded: [ClosedRange<Int64>] = []
    list.source.gapLoadRequested = { _, range, _ in loaded.append(range) }
    let row = HomeGap.rowID(lowerBound: Self.newest - 900)
    list.source.loadGap(row, end: .newer)
    #expect(loaded == [(Self.newest - 900)...(Self.newest - 400)])
    try await list.deliver([Self.picture(Self.newest - 600)])
    #expect(list.posts == [Self.newest, Self.newest - 600, Self.newest - 1_000])
    #expect(list.gaps.count == 1)
    list.source.gapLoadEnded(row, failure: nil, gaps: [])
    await list.settle()
    #expect(list.gaps.isEmpty)
  }

  @Test func theGapsBetweenTwoPostsAreOneRow() async throws {
    let gaps: [ClosedRange<Int64>] = [
      (Self.newest - 900)...(Self.newest - 800), (Self.newest - 500)...(Self.newest - 400),
      (Self.newest - 50)...(Self.newest - 40),
    ]
    let words = [100, 600, 950].map { Self.text(Self.newest - $0) }
    let list = try await List([Self.picture(Self.newest), Self.picture(Self.newest - 1_000)] + words, gaps: gaps)
    #expect(list.gaps == [(Self.newest - 900)...(Self.newest - 40)])
    // A post that fits comes between two of them.
    try await list.deliver([Self.picture(Self.newest - 450)])
    #expect(list.gaps == [gaps[2], (Self.newest - 900)...(Self.newest - 400)])
    // Home has a row for each.
    let home = try await List(
      [Self.picture(Self.newest), Self.picture(Self.newest - 1_000)] + words, condition: nil, gaps: gaps)
    #expect(home.gaps == gaps.reversed())
  }
}
