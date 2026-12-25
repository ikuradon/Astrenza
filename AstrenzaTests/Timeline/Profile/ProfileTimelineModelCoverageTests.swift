import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// What a profile shows from the coverage of the author's posts (decision 0002, "Profiles"), on the session's sync:
/// the four opens (nothing stored; a reopen after a partial page; offline; a newest page cut short above older stored
/// posts), the floor that only falls, the stretches that may miss posts, asked for as the reader comes near and marked
/// by no row, and the newest posts asked again when the author's relays changed.
@MainActor @Suite(.hangCap)
struct ProfileTimelineModelCoverageTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "profile-coverage-alice")
  let header = ProfileListState.headerRowID
  let end = HomeTimelineSource.gapRowID
  let clock = Clock()
  typealias Answer = FakeSync.QueryAnswer

  final class Clock {
    var now = 0.0
  }

  /// Ended with no relay answering: nothing claimed.
  static let unanswered = QueryEnd.partial([.stopped(FakeSync.pageRelay, .timeLimit)])

  func note(_ second: Int64) -> Event { alice.sign(createdAt: second, kind: 1, content: "note \(second)") }

  func session(_ store: RecordingStore) async throws -> (AccountSession, FakeSync) {
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    return (session, sync)
  }

  /// Runs the model until its lists exist; `ends`: until that many query ends were handled.
  func running(_ model: ProfileTimelineModel, ends: Int = 1) async -> Task<Void, Never> {
    let task = Task { await model.run() }
    await eventually { model.replies != nil && model.endsHandled >= ends && !model.newestRunning }
    return task
  }

  /// The rows of "With replies" after a tick: posts by their time, a gap row (a profile has none) by its id.
  func rows(_ model: ProfileTimelineModel) -> [String] {
    guard let list = model.replies else { return [] }
    clock.now += 1.0 / 60
    list.tick(now: clock.now)
    return list.rowIDs.compactMap { id in
      if id == header || id == end { return nil }
      return list.post(id).map { "\($0.createdAt)" } ?? id.rawValue
    }
  }

  func end(_ model: ProfileTimelineModel) -> TimelineEnd? {
    guard case .end(let end) = model.replies?.row(end)?.content else { return nil }
    return end
  }

  // MARK: The four opens

  /// Nothing stored, nothing covered: the header and the end row's loading state; each batch of the newest query
  /// applies at once below the header, newer ones too, while the end row's position is on screen; then the floor is
  /// what the query claimed, and older posts load by themselves. The mutant holds the newer batch under R11.
  @Test(arguments: [nil, HomeTimelineMutant.profileEmptyLoadLate])
  func aFirstOpenWithNothingStoredFillsTheEndRow(_ mutant: HomeTimelineMutant?) async throws {
    let store = RecordingStore([])
    let (session, sync) = try await session(store)
    await sync.setHoldQueries(true)
    await sync.setPostAnswers([Answer(events: [note(500)], coverage: [150...10_000])])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey, mutant: mutant)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.replies != nil }
    let hold = FakeHold()
    hold.onScreen = true
    model.replies?.growthHold = hold
    #expect(rows(model) == [])
    #expect(end(model) == .loading)
    for batch in [[note(300), note(200)], [note(400)]] {
      store.add(batch)
      await sync.store(batch)
      await eventually { batch.allSatisfy { model.replies?.materializer.post($0.id) != nil } }
      _ = rows(model)
    }
    if mutant == nil {
      #expect(rows(model) == ["400", "300", "200"])
      #expect(model.replies?.waitingLateCount == 0)
    } else {
      #expect(model.replies?.waitingLateCount == 1, "the mutant applied the newer batch")
    }
    await sync.finishQueries()
    await eventually { model.endsHandled == 1 }
    #expect(model.coverage.floor == 150)
    _ = rows(model)
    if mutant == nil { #expect(rows(model) == ["500", "400", "300", "200"]) }
    #expect(end(model) == .loading)
  }

  /// A reopen: the stored posts the last visit covered (1000...2000) show at once. The newest query's posts show below
  /// the header when it ended, on screen too: the reader opened the profile for them. What lies between its claim
  /// (2500...now) and the old coverage is asked for as the reader comes near, with no row that marks it. A claim that
  /// reaches the old coverage leaves nothing to ask.
  @Test(arguments: [false, true])
  func aReopenShowsTheNewestPostsAndAsksForWhatLiesBetween(_ reaches: Bool) async throws {
    let (session, sync) = try await session(RecordingStore([note(1100), note(1500), note(1900)]))
    await sync.setCovered([1000...2000])
    await sync.setHoldQueries(true)
    let claimed: ClosedRange<Int64> = reaches ? 1800...10_000 : 2500...10_000
    await sync.setPostAnswers([Answer(events: [note(2900), note(2800)], coverage: [1000...2000, claimed])])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.replies != nil }
    let hold = FakeHold()
    hold.onScreen = true
    model.replies?.growthHold = hold
    #expect(rows(model) == ["1900", "1500", "1100"])
    await sync.finishQueries()
    await eventually { model.endsHandled == 1 }
    #expect(rows(model) == ["2900", "2800", "1900", "1500", "1100"])
    #expect(model.coverage.floor == 1000)
    let replies = try #require(model.replies)
    replies.readerComes(near: try #require(replies.row(at: 1900)), now: clock.now)
    if reaches {
      #expect(model.holesToLoad.isEmpty && !model.holeRunning)
    } else {
      await eventually { model.endsHandled == 2 }
      let hole = PostListSubject.author(alice.publicKey).spec(since: 2001, until: 2499)
      #expect(await sync.postQueries.last == hole)
    }
  }

  /// Offline: the stored posts down to the floor show at once; the newest query ends at once, and the end row says why.
  @Test func offlineTheStoredPostsShowAndTheEndRowSaysWhy() async throws {
    let (session, sync) = try await session(RecordingStore([note(150), note(450), note(500)]))
    await sync.setCovered([100...200, 400...600])
    await sync.setPostAnswers([Answer(end: .partial([.paused(.networkPathDown)]))])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    #expect(rows(model) == ["500", "450", "150"])
    #expect(end(model) == .failed("No connection"))
    #expect(!model.newestAnswered)
  }

  /// Nothing covered, older posts stored (100, 200): every one shows. The newest query is cut: its posts (950, 900)
  /// arrive, and its claim starts at the second after its oldest post (901), since more posts may share that second.
  /// 900 still shows, and the posts from the cut second down are asked for as the reader comes near it.
  @Test func whatACutNewestPageLeftOutIsAskedForNearIt() async throws {
    let (session, sync) = try await session(RecordingStore([note(100), note(200)]))
    let how = QueryEnd.partial([.stopped(FakeSync.pageRelay, .timeLimit)])
    await sync.setPostAnswers([
      Answer(events: [note(950), note(900)], coverage: [901...10_000], end: how),
      Answer(events: [note(500)], coverage: [201...10_000]),
    ])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    #expect(rows(model) == ["950", "900", "200", "100"])
    #expect(model.coverage.floor == 901)
    let replies = try #require(model.replies)
    replies.readerComes(near: try #require(replies.row(at: 200)), now: clock.now)
    await eventually { model.endsHandled == 2 && replies.row(at: 500) != nil }
    #expect(await sync.postQueries.last == PostListSubject.author(alice.publicKey).spec(until: 900))
    #expect(rows(model) == ["950", "900", "500", "200", "100"])
  }

  // MARK: The floor

  /// A stored post below the floor waits; an older query's claim lowers the floor and the stretch it proves appends.
  @Test func aPostBelowTheFloorWaitsAndAppendsWhenTheFloorFalls() async throws {
    let store = RecordingStore([note(100)] + (3...6).map { note(Int64($0) * 100) })
    let (session, sync) = try await session(store)
    await sync.setCovered([300...10_000])
    await sync.setPostAnswers([Answer(), Answer(coverage: [0...10_000])])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let below = note(200)
    store.add([below])
    await sync.store([below])
    let marker = note(700)
    store.add([marker])
    await sync.store([marker])
    await eventually { model.replies?.materializer.post(marker.id) != nil }
    #expect(rows(model) == ["700", "600", "500", "400", "300"])
    model.shown?.readerComes()
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    #expect(rows(model) == ["700", "600", "500", "400", "300", "200", "100"])
  }

  /// A coverage that shrinks (retention, a withdrawal) never raises the floor: no shown post leaves, and a post stored
  /// later in it still shows. The mutant raises the floor.
  @Test(arguments: [nil, HomeTimelineMutant.profileFloorRises])
  func aShrinkingCoverageRemovesNoRowAndKeepsTheFloor(_ mutant: HomeTimelineMutant?) async throws {
    let store = RecordingStore((3...6).map { note(Int64($0) * 100) })
    let (session, sync) = try await session(store)
    await sync.setCovered([300...10_000])
    await sync.setPostAnswers([Answer(), Answer(coverage: [500...10_000], end: Self.unanswered)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey, mutant: mutant)
    let task = await running(model)
    defer { task.cancel() }
    model.shown?.readerComes()
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    #expect(rows(model) == ["600", "500", "400", "300"])
    let later = note(350)
    store.add([later])
    await sync.store([later])
    let marker = note(800)
    store.add([marker])
    await sync.store([marker])
    await eventually { model.replies?.materializer.post(marker.id) != nil }
    let shows = model.replies?.materializer.post(later.id) != nil
    #expect(shows == (mutant == nil), "floor \(String(describing: model.coverage.floor))")
  }

  // MARK: Relays

  /// At the open only a relay with a few old posts answered. A pull reaches the other one, whose newest pages end above
  /// them: what it holds between is asked for as the reader comes near.
  @Test func whatARelayThatAnswersLaterLeftOutIsAskedFor() async throws {
    let (session, sync) = try await session(RecordingStore([]))
    await sync.setPostAnswers([
      Answer(events: [note(100)], coverage: [0...10_000], end: Self.unanswered),
      Answer(events: [note(950), note(900)], coverage: [901...10_000]),
      Answer(events: [note(500)], coverage: [0...10_000]),
    ])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    await model.pulled(until: PullRound(session.pullHost))
    #expect(rows(model) == ["950", "900", "100"])
    let replies = try #require(model.replies)
    replies.readerComes(near: try #require(replies.row(at: 100)), now: clock.now)
    await eventually { model.endsHandled == 3 && replies.row(at: 500) != nil }
    #expect(rows(model) == ["950", "900", "500", "100"])
  }

  /// One of two relays stays silent, its old coverage above the posts asked for: the older posts of the other show, and
  /// the end row names no failure.
  @Test func aSilentRelayDoesNotHoldTheOlderPostsBack() async throws {
    let (session, sync) = try await session(RecordingStore([note(400), note(500)]))
    await sync.setCovered([400...10_000])
    await sync.setCoveredByTheOthers([200...10_000])
    await sync.setPostAnswers([Answer(), Answer(events: [note(300)], end: Self.unanswered)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    model.shown?.readerComes()
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    #expect(rows(model) == ["500", "400", "300"])
    #expect(model.coverage.floor == 200 && model.failure == nil)
  }

  /// The lists query brings a relay list naming other write relays: the newest posts are asked again. The same relays
  /// ask nothing more.
  @Test(arguments: [false, true])
  func aChangedRelayListAsksTheNewestPostsAgain(_ changes: Bool) async throws {
    func list(_ relay: String, at time: Int64) -> Event {
      alice.sign(createdAt: time, kind: 10_002, tags: [["r", relay, "write"]], content: "")
    }
    let store = RecordingStore([list("wss://relay.example.com", at: 10), note(100)])
    let (session, sync) = try await session(store)
    await sync.setHoldQueries(true)
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { await sync.heldQueryCount == 2 }
    store.add([list(changes ? "wss://relay.example.org" : "wss://relay.example.com", at: 20)])
    await sync.finishQueries()
    await eventually { model.endsHandled >= (changes ? 2 : 1) && !model.newestRunning }
    #expect(await sync.postQueries.count == (changes ? 2 : 1))
  }
}
