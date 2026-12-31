import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Mutes in Home (docs/spec.md, "Mutes"): muted posts are left out, a new mute dims what shows at the height it has,
/// and a pull to refresh takes that away and brings back what is no longer muted.
@MainActor @Suite(.hangCap)
struct HomeMuteTests {
  static let me = TestSigner(label: "mutes-me")
  static let alice = TestSigner(label: "mutes-alice")
  static let bob = TestSigner(label: "mutes-bob")

  static func note(_ second: Int64, by signer: TestSigner, _ tags: [NostrKit.Tag] = []) -> Event {
    signer.sign(createdAt: second, kind: 1, tags: tags, content: "note \(second)")
  }

  static func repost(_ second: Int64, of note: Event, by signer: TestSigner) -> Event {
    signer.sign(
      createdAt: second, kind: 6, tags: [["e", note.id.hex], ["p", note.pubkey.hex]], content: "")
  }

  static func quote(_ second: Int64, of note: Event, by signer: TestSigner) -> Event {
    Self.note(second, by: signer, [["q", note.id.hex, "", note.pubkey.hex]])
  }

  /// Bob muted, or nobody: the `version`th rules.
  static func rules(_ version: Int, mutesBob: Bool = true) -> MuteRules {
    MuteRules(
      mutesBob ? [MuteItem(kind: .person, value: bob.publicKey.hex)] : [], account: me.publicKey, at: 0,
      version: version)
  }

  /// Home of me, Alice and Bob, wired to a store as the app wires it.
  @MainActor
  final class List {
    let store: PostThreadSourceTests.SharedStore
    let feed: HomeFeed
    let source: HomeTimelineSource
    let hold = FakeHold()
    private(set) var batches: [TimelineApplyBatch] = []
    /// The rules a pull takes, and a post that is hidden.
    var atPull: MuteRules
    /// How often what a pull asks for was asked for.
    private(set) var pulls = 0
    /// The slices of time the end asked the relays for.
    private(set) var asked: [EndSliceRequest] = []
    /// The store reads that run.
    private var reads: [Task<Void, Never>] = []
    private var now = 1.0

    init(_ events: [Event], mutes: MuteRules = .none, saved: HomeSavedPosition? = nil) async throws {
      let authors = [me, alice, bob].map(\.publicKey)
      store = PostThreadSourceTests.SharedStore(events)
      feed = HomeFeed(
        store: store, authors: authors, account: me.publicKey, mutes: mutes, positions: MemoryHomePosition(saved))
      source = HomeTimelineSource(authors: Set(authors), account: me.publicKey, mutes: mutes, host: .manual())
      atPull = mutes
      source.mutes.judge = { [feed] in try? await feed.judge($0) }
      source.mutes.current = { [unowned self] in atPull }
      source.mutes.atPull = { [unowned self] in
        pulls += 1
        return atPull
      }
      source.refreshAction = { _ in }
      source.addApplyObserver { [unowned self] in batches.append($0) }
      source.loadsOlderPosts(
        read: { [unowned self] request in
          reads.append(
            Task {
              guard let page = try? await self.feed.older(request) else { return }
              self.source.olderLoaded(page, for: request)
            })
        }, ask: { [unowned self] in asked.append($0) })
      source.rangeCountRequested = { [unowned self] request in
        reads.append(
          Task {
            guard let count = try? await self.feed.rangeCount(request) else { return }
            self.source.rangeCounted(count, for: request)
          })
      }
      var conditions = HomeEndConditions()
      (conditions.started, conditions.homeFloor) = (true, 0)
      source.setEndConditions(conditions)
      hold.distance = 10
      source.growthHold = hold
      let opening = try await feed.restoringWindow()
      source.start(opening.window)
      if let restore = opening.restore { source.restore(restore) }
      tick()
    }

    func tick() {
      now += 1.0 / 60
      source.tick(now: now)
    }

    /// Ticks until no store read runs.
    func readAll() async {
      tick()
      while let read = reads.first {
        await read.value
        reads.removeFirst()
        tick()
      }
    }

    /// A batch the sync stored, as the app hands it over.
    func deliver(_ events: [Event]) async throws {
      store.add(events)
      let read = try await feed.judged(events)
      source.receive(events, context: read.context, muted: read.muted)
      tick()
    }

    func setMutes(_ rules: MuteRules) async {
      atPull = rules
      source.setMutes(rules)
      await source.mutes.judging?.value
      tick()
    }

    func pull() async {
      source.refresh()
      while source.isRefreshing { await Task.yield() }
      tick()
    }

    /// The seconds of the posts shown, newest first.
    var posts: [Int64] { source.rowIDs.compactMap { source.post($0)?.createdAt } }

    /// The rows any batch declared a change of height for.
    var resized: [TimelineRowID] { batches.flatMap(\.heightChanges.keys) }

    func post(_ event: Event) -> HomePost? { source.post(HomeTimelineSource.rowID(event.id)) }
  }

  // MARK: Left out

  @Test func aMutedPostHasNoRowAndIsNotUnread() async throws {
    let list = try await List([Self.note(100, by: Self.alice), Self.note(90, by: Self.bob)], mutes: Self.rules(1))
    #expect(list.posts == [100])
    try await list.deliver([Self.note(110, by: Self.bob), Self.note(120, by: Self.alice)])
    #expect(list.posts == [120, 100])
    #expect(list.source.unreadCount == 1)
  }

  @Test func aPageOfMutedPostsReadsOnToTheOnesBelow() async throws {
    let muted = (1...Int64(HomeStoreReads.pageLimit + 20)).map { Self.note(1_000 + $0, by: Self.bob) }
    let list = try await List(muted + [Self.note(500, by: Self.alice)], mutes: Self.rules(1))
    #expect(list.posts.isEmpty)
    list.hold.distance = 0
    await list.readAll()
    #expect(list.posts == [500])
  }

  @Test func aNewPostShowsAboveAPageOfMutedPosts() async throws {
    let muted = (1...Int64(HomeStoreReads.pageLimit + 20)).map { Self.note(1_000 + $0, by: Self.bob) }
    let list = try await List(muted, mutes: Self.rules(1))
    try await list.deliver([Self.note(2_000, by: Self.alice)])
    #expect(list.posts == [2_000])
  }

  @Test func aRelaunchOnAMutedPostOpensAtTheNextOlderOne() async throws {
    let events = [Self.note(300, by: Self.alice), Self.note(200, by: Self.bob), Self.note(100, by: Self.alice)]
    let saved = HomeSavedPosition(post: events[1].id, offset: -20)
    let list = try await List(events, mutes: Self.rules(1), saved: saved)
    #expect(
      list.source.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(events[2].id), offset: 0))
  }

  // MARK: A mute while the list shows

  @Test func aNewMuteDimsWhatShowsAndThePullTakesItAway() async throws {
    let events = [Self.note(300, by: Self.alice), Self.note(200, by: Self.bob), Self.note(100, by: Self.alice)]
    let list = try await List(events)
    // One that waits for a fling's end is not shown yet.
    list.hold.decelerating = true
    list.tick()
    try await list.deliver([Self.note(400, by: Self.bob)])
    #expect(list.source.unreadCount == 1)
    await list.setMutes(Self.rules(1))
    list.hold.decelerating = false
    list.tick()
    #expect(list.posts == [300, 200, 100])
    #expect(list.source.unreadCount == 0)
    #expect(list.post(events[1])?.mute == .dimmed)
    #expect(list.resized.isEmpty)

    // The rows on screen: the user asked for it, so R11 does not hold the removal back.
    list.hold.onScreen = true
    await list.pull()
    #expect(list.posts == [300, 100])
    #expect(list.batches.last?.removedIDs == [HomeTimelineSource.rowID(events[1].id)])
  }

  @Test func thePostsOfAnEndedMuteReturnAtThePull() async throws {
    let events = [Self.note(300, by: Self.alice), Self.note(200, by: Self.bob), Self.note(100, by: Self.bob)]
    let list = try await List(events, mutes: Self.rules(1))
    #expect(list.posts == [300])
    list.atPull = Self.rules(2, mutesBob: false)
    list.hold.onScreen = true
    await list.pull()
    #expect(list.posts == [300, 200, 100])
  }

  /// The batch was read and judged before the mute, and arrives after it.
  @Test func aBatchJudgedByOlderRulesIsJudgedAgain() async throws {
    let list = try await List([Self.note(100, by: Self.alice)])
    let late = Self.note(200, by: Self.bob)
    list.store.add([late])
    let read = try await list.feed.judged([late])
    await list.setMutes(Self.rules(1))
    list.source.receive([late], context: read.context, muted: read.muted)
    await list.source.mutes.judging?.value
    list.tick()
    #expect(list.posts == [100])
  }

  // MARK: Reposts and quotes

  @Test func aRepostOfAMutedPostIsLeftOut() async throws {
    let note = Self.note(100, by: Self.bob)
    let reposts = [Self.repost(200, of: note, by: Self.alice), Self.repost(300, of: note, by: Self.me)]
    let list = try await List([note, Self.note(50, by: Self.alice)] + reposts, mutes: Self.rules(1))
    #expect(list.posts == [50])
  }

  /// A repost that does not name the author it reposts: its placeholder shows already, never grows by the muted post, and
  /// leaves once it is off screen (R11).
  @Test func aRepostWhoseMutedPostArrivesLateWaitsWhileItIsOnScreen() async throws {
    let note = Self.note(100, by: Self.bob)
    let repost = Self.alice.sign(createdAt: 200, kind: 6, tags: [["e", note.id.hex]], content: "")
    let list = try await List([repost, Self.note(50, by: Self.alice)], mutes: Self.rules(1))
    list.hold.onScreen = true
    // Not a post of this list: only what the repost names.
    try await list.deliver([note])
    let shown = try #require(list.post(repost))
    #expect(shown.repostedPost == nil)
    #expect(HomeNoteCardContent.repost(shown, targetAuthor: nil, mobileData: false).status.text == "Muted")
    #expect(list.posts == [200, 50])
    #expect(list.resized.isEmpty)
    list.hold.onScreen = false
    list.tick()
    #expect(list.posts == [50])
  }

  @Test func aMutedQuoteKeepsTheHeightOfTheLoadingCard() async throws {
    let note = Self.note(100, by: Self.bob)
    let quote = Self.quote(200, of: note, by: Self.alice)
    let list = try await List([quote], mutes: Self.rules(1))
    let loading = HomeTimelineSource.layout(of: try #require(list.post(quote)))
    try await list.deliver([note])
    let shown = try #require(list.post(quote))
    #expect(shown.card?.state == .muted)
    #expect(shown.quotedPost == nil)
    #expect(HomeTimelineSource.layout(of: shown) == loading)
    #expect(list.resized.isEmpty)
  }

  @Test func aQuoteMutedWhileItShowsKeepsItsBoxUntilThePull() async throws {
    let note = Self.note(100, by: Self.bob)
    let quote = Self.quote(200, of: note, by: Self.alice)
    let list = try await List([note, quote])
    let drawn = HomeTimelineSource.layout(of: try #require(list.post(quote)))
    await list.setMutes(Self.rules(1))
    let dimmed = try #require(list.post(quote))
    #expect(dimmed.card?.isDimmed == true)
    #expect(HomeTimelineSource.layout(of: dimmed) == drawn)
    #expect(list.resized.isEmpty)
    await list.pull()
    #expect(list.post(quote)?.card?.state == .muted)
    #expect(list.batches.last?.heightChanges.keys.contains(HomeTimelineSource.rowID(quote.id)) == true)
  }
}
