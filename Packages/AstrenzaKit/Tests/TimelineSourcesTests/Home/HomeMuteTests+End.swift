import NostrKit
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The end of Home over muted posts: the relays' slices count for what the list shows of them.
extension HomeMuteTests {
  static let hour: Int64 = 3_600
  static let opened: Int64 = 1_000_000

  /// Every slice but the second, which finds nothing, brings a post of Bob. The store holds an old post of Alice in the
  /// fifth: the day without posts starts again there.
  @Test func theEndStopsAfterADayWithOnlyMutedPosts() async throws {
    let homeFloor = Self.opened - 14 * Self.hour
    let old = homeFloor - 20 * Self.hour
    let events = [Self.note(Self.opened, by: Self.alice), Self.note(old, by: Self.alice)]
    let list = try await List(events, mutes: Self.rules(1))
    await list.reachEnd(homeFloor: homeFloor, costly: false)
    var answered = 0
    while answered < 9, list.asked.count > answered {
      answered += 1
      try await list.answer(answered == 2 ? [] : [Self.note(try #require(list.asked.last).through - 10, by: Self.bob)])
    }
    #expect(list.asked.map { ($0.span + 1) / Self.hour } == [1, 2, 4, 8, 16, 24])
    #expect(list.posts == [Self.opened, old])
    guard case .quiet = list.end else {
      Issue.record("the end says \(String(describing: list.end))")
      return
    }
  }

  @Test func mutedPostsDoNotUseUpATapOnMobileData() async throws {
    let list = try await List([Self.note(Self.opened, by: Self.alice)], mutes: Self.rules(1))
    await list.reachEnd(homeFloor: Self.opened, costly: true)
    try await list.answer(outcome: .waiting(.mobileData))
    list.source.loadGap(HomeTimelineSource.gapRowID)
    await list.settle()
    for signer in [Self.bob, Self.alice] {
      let from = try #require(list.asked.last).through - 100
      try await list.answer((0..<Int64(HomeEndState.tapPosts)).map { Self.note(from - $0, by: signer) })
    }
    #expect(list.asked.map(\.tapped) == [false, true, true, false])
  }
}

extension HomeMuteTests.List {
  var end: TimelineEnd? {
    guard case .end(let end) = source.row(HomeTimelineSource.gapRowID)?.content else { return nil }
    return end
  }

  func settle() async { for _ in 0..<6 { await readAll() } }

  /// The reader comes to the end; Home's gaps are reported down to `homeFloor`.
  func reachEnd(homeFloor: Int64, costly: Bool) async {
    var conditions = HomeEndConditions()
    (conditions.started, conditions.homeFloor, conditions.costly) = (true, homeFloor, costly)
    source.setEndConditions(conditions)
    hold.distance = 0
    await settle()
  }

  /// The last slice asked ends with `events` stored; like the sync, it counts what the store holds, muted or not.
  func answer(_ events: [Event] = [], outcome: EndSliceOutcome = .answered(holes: false, cut: false)) async throws {
    let request = try #require(asked.last)
    let slice = (request.through - request.span)...request.through
    if !events.isEmpty { try await deliver(events) }
    var result = EndSliceResult(slice: slice, outcome: outcome)
    if case .answered = outcome { result.askedDownTo = slice.lowerBound }
    let stored = try store.events(matching: Filter(kinds: [1, 6], since: slice.lowerBound, until: slice.upperBound))
    result.posts = min(EndLoader.fewPosts, stored.count)
    source.olderSliceEnded(result, for: request)
    await settle()
  }
}
