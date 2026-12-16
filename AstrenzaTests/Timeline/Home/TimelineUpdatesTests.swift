import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// What differs between a live timeline (Home: a live stream) and a bounded one (a profile: query pages), and what the
/// screen that hosts it adds (decision 0005, section 3): each rule is pinned for both, so that neither side of a
/// difference can be lost.
@MainActor @Suite(.hangCap)
struct TimelineUpdatesTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let end = HomeTimelineSource.gapRowID
  let header = ProfileListState.headerRowID

  enum List: String, CaseIterable, Sendable {
    /// Home: live, counts unread posts, no header.
    case home
    /// A profile: bounded, counts nothing, a header above the rows and the end row below them.
    case profile
  }

  private func makeSource(
    _ list: List, _ page: [Event], rowCap: Int = HomeMaterializer.defaultRowCap, gaps: [ClosedRange<Int64>] = [],
    mutant: HomeTimelineMutant? = nil
  ) -> (HomeTimelineSource, ProfileRecorder) {
    let source =
      switch list {
      case .home: HomeTimelineSource(authors: [alice], rowCap: rowCap, mutant: mutant)
      case .profile:
        HomeTimelineSource(profile: ProfileHeader(author: alice), tab: .replies, rowCap: rowCap, mutant: mutant)
      }
    #expect(source.updates == (list == .home ? .live : .bounded))
    #expect(source.screen.countsUnread == (list == .home))
    let recorder = ProfileRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: false)
    source.showGaps(gaps)
    recorder.tick(source)
    return (source, recorder)
  }

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  private func posts(_ source: HomeTimelineSource) -> [TimelineRowID] {
    source.rowIDs.filter { source.post($0) != nil }
  }

  /// Live: a post newer than every shown post applies at once above them, even on screen. Bounded: it lands below the
  /// header, between two shown rows, so it waits under R11 while that boundary is on screen.
  @Test(arguments: List.allCases)
  func aNewerPostIsATopInsertOnlyInALiveList(_ list: List) {
    let shown = Fix.event(alice, 200)
    let (source, recorder) = makeSource(list, [shown])
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    let newer = Fix.event(alice, 300)
    source.receive([newer])
    recorder.tick(source)
    switch list {
    case .home:
      #expect(posts(source) == ids([newer, shown]))
      #expect(source.waitingLateCount == 0)
    case .profile:
      #expect(posts(source) == ids([shown]))
      #expect(source.waitingLateCount == 1)
    }
  }

  /// Home's tab shows an unread badge and "N new"; a profile counts neither.
  @Test(arguments: List.allCases)
  func onlyAScreenThatCountsUnreadPostsCountsThem(_ list: List) {
    let shown = Fix.event(alice, 200)
    let (source, recorder) = makeSource(list, [shown])
    let hold = FakeHold()
    source.growthHold = hold
    source.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(shown.id), offset: 0)
    let newer = Fix.event(alice, 300)
    source.receive([newer])
    recorder.tick(source)
    #expect(posts(source) == ids([newer, shown]))
    let counts = (source.unreadCount, source.newPostsCount)
    switch list {
    case .home: #expect(counts == (1, 1))
    case .profile: #expect(counts == (0, 0))
    }
  }

  /// Bounded: an older page lands above the end row and the batch names it as the row it fills, so the post above it
  /// stays when the end row is the anchor. Live: an older post appends below the last row and fills no row.
  @Test(arguments: List.allCases)
  func anAppendedOlderPageFillsTheEndRowOnlyInABoundedList(_ list: List) {
    let shown = Fix.event(alice, 300)
    let (source, recorder) = makeSource(list, [shown])
    let older = Fix.event(alice, 200)
    source.receive([older])
    recorder.tick(source)
    #expect(posts(source) == ids([shown, older]))
    switch list {
    case .home: #expect(recorder.batches.last?.filledGaps == [])
    case .profile: #expect(recorder.batches.last?.filledGaps == [end])
    }
  }

  /// At the row cap, a live list closes with the plain gap row; a bounded list's end row says it shows the newest posts
  /// and asks for nothing more.
  @Test(arguments: List.allCases)
  func theRowCapClosesALiveListWithAGapRowAndCapsABoundedListsEndRow(_ list: List) {
    let page = [Fix.event(alice, 300), Fix.event(alice, 200), Fix.event(alice, 100)]
    let (source, recorder) = makeSource(list, page, rowCap: 2)
    recorder.tick(source)
    #expect(posts(source) == ids([page[0], page[1]]))
    #expect(source.rowIDs.last == end)
    #expect(source.rowIDs.filter { $0 == end }.count == 1)
    switch (list, source.row(end)?.content) {
    case (.home, .gap), (.profile, .profileEnd(.capped)): break
    case (_, let content): Issue.record("the row closing the window shows \(String(describing: content))")
    }
  }

  /// A bounded list's end row asks for the next older page; a live list's closing row loads nothing.
  @Test(arguments: List.allCases)
  func onlyABoundedListsEndRowLoadsOlderPosts(_ list: List) {
    // Home's window closes at the cap to show its closing row; a capped end row would ask for nothing.
    let page = [Fix.event(alice, 300), Fix.event(alice, 200), Fix.event(alice, 100)]
    let (source, recorder) = makeSource(list, page, rowCap: list == .home ? 2 : HomeMaterializer.defaultRowCap)
    var olderAsked = 0
    var gapLoads = 0
    source.profile?.actions = { if $0 == .loadOlder { olderAsked += 1 } }
    source.gapLoadRequested = { _, _ in gapLoads += 1 }
    source.setEnd(.more)
    recorder.tick(source)
    #expect(source.rowIDs.last == end)
    source.loadGap(end)
    #expect(gapLoads == 0)
    #expect(olderAsked == (list == .profile ? 1 : 0))
  }

  /// The sync's automatic backfill belongs to the live stream: only a live list tells it the gap rows on screen.
  @Test(arguments: List.allCases)
  func onlyALiveListTellsTheBackfillItsGapRowsOnScreen(_ list: List) {
    let page = [Fix.event(alice, 500), Fix.event(alice, 300), Fix.event(alice, 150)]
    let (source, recorder) = makeSource(list, page, gaps: [201...399])
    #expect(source.rowIDs.contains(HomeGap.rowID(lowerBound: 201)))
    var told: [[ClosedRange<Int64>]] = []
    source.gapsOnScreenChanged = { told.append($0) }
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    recorder.tick(source)
    switch list {
    case .home: #expect(told == [[201...399]])
    case .profile: #expect(told.isEmpty)
    }
  }

  /// A screen with a header takes its author's kind 0 from what the store inserted and its pictures from the
  /// resolvers, as content-only resolves; a screen without one has no header row.
  @Test(arguments: List.allCases)
  func onlyAScreenWithAHeaderShowsAndResolvesIt(_ list: List) {
    let (source, recorder) = makeSource(list, [Fix.event(alice, 100)])
    let picture = "https://media.example.com/avatar.png"
    source.receive([Fix.event(alice, 50, kind: 0, content: #"{"name":"alice","picture":"\#(picture)"}"#)])
    recorder.tick(source)
    #expect(source.rowIDs.contains(header) == (list == .profile))
    guard list == .profile else { return }
    guard case .profileHeader(let named) = source.row(header)?.content else {
      Issue.record("no header")
      return
    }
    #expect(named.header.profile?.name == "alice")
    source.receive(resolved: [.image(picture, .avatar)])
    recorder.tick(source)
    #expect(recorder.batches.last?.updatedIDs.contains(header) == true)
    #expect(recorder.batches.last?.heightChanges.isEmpty == true)
    guard case .profileHeader(let resolved) = source.row(header)?.content else {
      Issue.record("no header")
      return
    }
    #expect(resolved.header.picturesReady == named.header.picturesReady + 1)
  }

  /// The profile's gap row mutants break a bounded list only: a live list keeps its gap row rules under each of them.
  @Test(arguments: [HomeTimelineMutant.profileGapTopInsert, .profileGapIgnoresHold, .profileGapReplacesPosts])
  func aLiveListKeepsItsGapRowRulesUnderTheProfileGapMutants(_ mutant: HomeTimelineMutant) {
    let page = [Fix.event(alice, 500), Fix.event(alice, 300), Fix.event(alice, 150)]
    let (source, recorder) = makeSource(.home, page, mutant: mutant)
    let hold = FakeHold()
    source.growthHold = hold
    hold.onScreen = mutant == .profileGapTopInsert
    hold.decelerating = mutant == .profileGapIgnoresHold
    recorder.tick(source)
    source.showGaps([201...399])
    recorder.tick(source)
    let gap = HomeGap.rowID(lowerBound: 201)
    if mutant != .profileGapReplacesPosts {
      #expect(!source.rowIDs.contains(gap), "the gap row applied on screen or during a momentum")
    }
    hold.onScreen = false
    hold.decelerating = false
    recorder.tick(source)
    #expect(source.rowIDs == ids([page[0], page[1]]) + [gap] + ids([page[2]]))
    #expect(recorder.batches.allSatisfy { $0.removedIDs.isEmpty }, "a gap row took a post's place")
  }
}
