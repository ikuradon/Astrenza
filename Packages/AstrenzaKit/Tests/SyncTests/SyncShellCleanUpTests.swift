import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import StoreCore
import Synchronization
import Testing

@testable import Store
@testable import Sync
@testable import SyncCore

/// A clean-up while the account's sync runs (docs/spec.md, "Storage").
@Suite(.serialized, .hangCap)
struct SyncShellCleanUpTests {
  typealias Fix = SyncFixtures
  typealias World = SideWorld

  static let day: Int64 = 86_400

  /// Author 0 on relay A and author 1 on relay B, covered for 40 days, with old posts of both.
  static func covered() throws -> (GRDBStore, [Event]) {
    let store = try GRDBStore()
    var posts: [Event] = []
    for (author, relay) in [(Fix.authors[0], Fix.relayA), (Fix.authors[1], Fix.relayB)] {
      for days in [39, 35, 31, 20] as [Int64] {
        posts.append(author.sign(createdAt: Fix.now - days * day, kind: 1, content: "\(days) days old"))
      }
      let shape = Filter(authors: [author.publicKey], kinds: SyncConfig().kinds).shape
      try store.recordFilterShape(shape, relay: relay, account: Fix.account.publicKey)
      try store.recordCompleted(
        CoverageInterval(relay: relay, shape: shape, since: Fix.now - 40 * day, until: Fix.now - 10),
        account: Fix.account.publicKey)
    }
    _ = try store.ingest(posts, from: nil)
    return (store, posts)
  }

  /// Every step until nothing is left, two events each.
  static func cleanUp(_ bed: SyncTestBed) async -> [RetentionReport] {
    var reports: [RetentionReport] = []
    while reports.last?.isDone != true {
      let from = reports.last?.through ?? .min
      async let step = bed.sync.cleanUp {
        RetentionPolicy(before: Fix.now - 30 * day, accounts: [], from: from, limit: 2)
      }
      await bed.settle()
      guard let report = await step else { return reports }
      reports.append(report)
    }
    return reports
  }

  /// What was deleted is history, not a hole: Home that runs shows no gap for it, and what streams goes on counting.
  @Test func homeHasNoGapWhereOldPostsWereDeleted() async throws {
    let (store, posts) = try Self.covered()
    let bed = try World.make(store: store)
    await bed.discoverAndStart()
    #expect(await bed.state.gaps.isEmpty)
    let streaming = await bed.sync.machine?.relays[Fix.relayA]?.pieceStart
    #expect(streaming != nil)
    let reports = await Self.cleanUp(bed)
    #expect(reports.map(\.evicted.count) == [2, 2, 2, 0])
    for post in posts {
      #expect(try (store.event(id: post.id) != nil) == (post.createdAt > Fix.now - 30 * Self.day))
    }
    #expect(await bed.state.gaps.isEmpty)
    #expect(await bed.sync.machine?.relays[Fix.relayA]?.pieceStart == streaming, "no step cuts the stream's coverage")
    let notes = await bed.state.notes.filter { if case .retention = $0 { true } else { false } }
    #expect(notes == [.retention(evicted: 6, shrunkCoverage: 6, sweptRelayRecords: 0)], "one line, not one each step")
  }

  /// Somebody's posts are missing from before the newest deleted post until long after it: they were covered before, and
  /// none of that coverage is left. What the user keeps of the hole is a gap still, also after the next launch, and
  /// loading it brings the posts.
  @Test func aHoleThatGoesOnAboveWhatWasDeletedStaysAGap() async throws {
    let (store, _) = try Self.covered()
    let (author, account) = (Fix.authors[1], Fix.account.publicKey)
    let shape = Filter(authors: [author.publicKey], kinds: SyncConfig().kinds).shape
    let hole = (Fix.now - 35 * Self.day)...(Fix.now - 7 * Self.day)
    try store.withdrawCompleted(
      CoverageInterval(relay: Fix.relayB, shape: shape, since: hole.lowerBound, until: hole.upperBound),
      account: account)
    let missing = author.sign(createdAt: Fix.now - 15 * Self.day, kind: 1, content: "missing")
    let bed = try SyncWorld.make(notes: [1: [missing]], store: store)
    await bed.discoverAndStart()
    #expect(await bed.state.gaps == [hole])
    _ = await Self.cleanUp(bed)
    // The newest post deleted is 31 days old.
    let left = (Fix.now - 31 * Self.day + 1)...hole.upperBound
    #expect(await bed.state.gaps == [left])
    await bed.sync.stop()

    let next = try SyncWorld.make(notes: [1: [missing]], store: store)
    await next.discoverAndStart()
    #expect(await next.state.gaps == [left], "after the next launch")
    let fill = Task { await next.sync.fillGap(left) }
    guard await spin(until: { await next.state.fillingGap }) else { return }
    await next.settle()
    #expect(await fill.value.gaps.isEmpty)
    #expect(try store.event(id: missing.id) != nil)
  }

  /// A timeline of the user's has one start for everybody. It rises with the posts deleted below it, in the list that
  /// is open and in what the store keeps for the next time.
  @Test func aTimelineHasNoGapWhereOldPostsWereDeleted() async throws {
    let (store, _) = try Self.covered()
    let depth = Fix.now - 40 * Self.day
    try store.saveDepth(depth, of: "theirs", account: Fix.account.publicKey)
    let bed = try World.make(store: store)
    await bed.discoverAndStart()
    let timeline = await bed.sync.openTimeline(.home(of: World.person.publicKey), shownDownTo: depth)
    await bed.settle()
    #expect(await bed.side.plan?.follows == 2)
    #expect(await bed.side.gaps.isEmpty)
    _ = await Self.cleanUp(bed)
    #expect(await bed.side.gaps.isEmpty)
    let kept = try #require(try store.depth(of: "theirs", account: Fix.account.publicKey))
    #expect(kept == Fix.now - 31 * Self.day + 1)
    await timeline.close()
    _ = await bed.sync.openTimeline(.home(of: World.person.publicKey), shownDownTo: kept)
    await bed.settle()
    #expect(await bed.side.gaps.isEmpty, "opened again")
  }

  /// So with a relay's timeline, whose coverage names no author.
  @Test func aRelaysTimelineHasNoGapWhereOldPostsWereDeleted() async throws {
    let store = try GRDBStore()
    let (account, depth) = (Fix.account.publicKey, Fix.now - 40 * Self.day)
    let shape = Filter(kinds: [1, 5, 6]).shape
    try store.recordFilterShape(shape, relay: Fix.relayC, account: account)
    try store.recordCompleted(
      CoverageInterval(relay: Fix.relayC, shape: shape, since: depth, until: Fix.now - 10), account: account)
    let posts = [39, 31, 20].map { World.stranger.sign(createdAt: Fix.now - $0 * Self.day, kind: 1, content: "\($0)") }
    _ = try store.ingest(posts, from: Fix.relayC)
    try store.saveDepth(depth, of: "relays", account: account)
    let bed = try World.make(store: store)
    await bed.discoverAndStart()
    let subject = TimelineSubject.filter(try #require(PostFilter(relays: [Fix.relayC])))
    _ = await bed.sync.openTimeline(subject, shownDownTo: depth)
    await bed.settle()
    #expect(await bed.side.gaps.isEmpty)
    _ = await Self.cleanUp(bed)
    #expect(try posts.map { try store.event(id: $0.id) != nil } == [false, false, true])
    #expect(await bed.side.gaps.isEmpty)
    #expect(try store.depth(of: "relays", account: account) == Fix.now - 31 * Self.day + 1)
  }

  /// The place being read is asked for right before the step, not when the clean-up was asked for: that can be long
  /// before, while a relay pages. A sync that stops meanwhile deletes nothing, and whoever waits hears of it.
  @Test func thePolicyIsAskedForInTheSlotAndASyncThatStopsAsksForNone() async throws {
    let (store, posts) = try Self.covered()
    let bed = try World.make(configure: [Fix.relayA: { $0.neverAnswer = true }], store: store)
    await bed.discoverAndStart()
    #expect(await bed.sync.machine?.ranges.isEmpty == false, "relay A's resume pages")
    let asked = Mutex(0)
    async let step = bed.sync.cleanUp {
      asked.withLock { $0 += 1 }
      return RetentionPolicy(before: Fix.now, accounts: [])
    }
    guard await spin(until: { await !bed.sync.retention.calls.isEmpty }) else { return }
    await bed.settle()
    #expect(asked.withLock { $0 } == 0)
    await bed.sync.stop()
    #expect(await step == nil)
    #expect(asked.withLock { $0 } == 0)
    #expect(try posts.allSatisfy { try store.event(id: $0.id) != nil })
  }

  /// The app is left while a step waits for a relay that pages. Nobody waits for the step any more, and once the relay
  /// was given up it deletes nothing. The clean-up after it has its turn.
  @Test func aCleanUpThatWasCancelledDeletesNothingLater() async throws {
    let (store, posts) = try Self.covered()
    let bed = try World.make(configure: [Fix.relayA: { $0.neverAnswer = true }], store: store)
    await bed.discoverAndStart()
    let step = Task { await bed.sync.cleanUp { RetentionPolicy(before: Fix.now, accounts: []) } }
    guard await spin(until: { await !bed.sync.retention.calls.isEmpty }) else { return }
    await bed.settle()
    step.cancel()
    #expect(await step.value == nil)
    await bed.advance(by: .seconds(31))
    #expect(await bed.sync.retention.calls.isEmpty, "the slot was open")
    #expect(try posts.allSatisfy { try store.event(id: $0.id) != nil })
    let reports = await Self.cleanUp(bed)
    #expect(reports.map(\.evicted.count) == [2, 2, 2, 0])
  }
}
