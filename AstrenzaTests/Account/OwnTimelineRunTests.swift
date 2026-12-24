import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import Sync
import SyncCore
import Testing
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// The runs of a timeline with posts of its own (docs/spec.md, "Timelines"), each over a second sync that it opens and
/// closes.
@MainActor @Suite(.hangCap)
struct OwnTimelineRunTests {
  let backend = FakeBackend()
  let me = TestSigner(label: "own-run-me")
  let alice = TestSigner(label: "own-run-alice")
  let bob = TestSigner(label: "own-run-bob")
  let store = RecordingStore([])

  private func note(_ author: TestSigner, _ second: Int64) -> Event {
    author.sign(createdAt: second, kind: 1, content: "words \(second)")
  }

  /// Bob's Home, or another subject, in Home's place, over a store that holds this. The account follows Alice.
  private func opened(
    _ events: [Event], _ subject: TimelineSubject? = nil
  ) async throws -> (HomeTimelineModel, FakeSync) {
    backend.timelineStore = store
    store.add(events)
    let session = try AccountSession(account: me.publicKey, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey])
    await sync.finishDiscovery()
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    let timelines = session.makeTimelines()
    timelines.add(.own(subject ?? .home(of: bob.publicKey)))
    let timeline = try #require(timelines.listed.first)
    let model = HomeTimelineModel(session: session, timeline: timeline)
    model.nextFrame = { await Task.yield() }
    return (model, sync)
  }

  /// The run's second sync, once it was asked for.
  private func own(_ sync: FakeSync, _ number: Int) async throws -> FakeOwnTimeline {
    await eventually { await sync.opened.count == number }
    return try #require(await sync.opened.last)
  }

  private func list(_ model: HomeTimelineModel, after left: HomeTimelineSource? = nil) async throws
    -> HomeTimelineSource
  {
    await eventually { model.source != nil && model.source !== left }
    let source = try #require(model.source)
    source.tick(now: 1)
    return source
  }

  private func posts(_ source: HomeTimelineSource) -> [Int64] {
    source.rowIDs.compactMap { source.post($0)?.createdAt }
  }

  /// A restart: the first run is still at its last step when the second one shows its list. It closes its own sync, not
  /// the one the list on screen is read with.
  @Test func aRunThatEndsLateClosesOnlyItsOwnSync() async throws {
    let (model, sync) = try await opened([note(alice, 1_000), note(alice, 400)])
    // Unlike a stream, it does not end with the task.
    var held: CheckedContinuation<Void, Never>?
    model.nextFrame = {
      guard held == nil else { return await Task.yield() }
      await withCheckedContinuation { held = $0 }
    }
    let first = Task { await model.run() }
    let left = try await own(sync, 1)
    #expect(left.shownDownTo == nil)
    await left.find([alice.publicKey], floor: 500)
    let shown = try await list(model)
    #expect(posts(shown) == [1_000], "below that second the store may lack others' posts")
    shown.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(note(alice, 1_000).id), offset: 0)
    let finger = FakeHold()
    finger.tracking = true
    shown.growthHold = finger
    await left.find([alice.publicKey, bob.publicKey], floor: 500)
    await eventually { held != nil }

    first.cancel()
    finger.tracking = false
    let second = Task { await model.run() }
    defer { second.cancel() }
    let now = try await own(sync, 2)
    #expect(now.shownDownTo == 500, "the sync says what is missing down to where the list was")
    await now.find([alice.publicKey, bob.publicKey], floor: 500)
    _ = try await list(model, after: shown)
    #expect(await !left.isClosed, "the first run is still at that step")
    held?.resume()
    await first.value
    #expect(await left.isClosed)
    #expect(await !now.isClosed)
    #expect(model.own != nil)
  }

  /// Until their follow list is found only their own posts show. The others' come at once then, though the timeline is
  /// on screen, and the list stays where it is.
  @Test func aFollowListFoundLateFillsTheListOnScreen() async throws {
    let (model, sync) = try await opened([note(alice, 1_000), note(bob, 900)])
    model.appeared()
    let run = Task { await model.run() }
    defer { run.cancel() }
    let own = try await own(sync, 1)
    await own.find([bob.publicKey], floor: 500, missesList: true)
    let before = try await list(model)
    #expect(posts(before) == [900])
    let place = TimelineAnchor(rowID: HomeTimelineSource.rowID(note(bob, 900).id), offset: -3)
    before.readingAnchor = place
    await own.find([alice.publicKey, bob.publicKey], floor: 500)
    let after = try await list(model, after: before)
    #expect(posts(after) == [1_000, 900])
    #expect(after.pendingRestore == place)
  }

  /// The account's follow list, as the device has it.
  private func follows(_ people: TestSigner..., second: Int64) -> Event {
    me.sign(createdAt: second, kind: 3, tags: people.map { ["p", $0.publicKey.hex] }, content: "")
  }

  /// Of two posts with as many hashtags only the stranger's folds in a hashtag's timeline, and a pull shows it once the
  /// account follows them, or the settings say to fold nothing. While no follow list was found nobody is a stranger,
  /// though discovery has ended.
  @Test func aHashtagsTimelineFoldsWhatAStrangerSends() async throws {
    let tags = (0..<30).map { NostrKit.Tag(["t", "tag\($0)"]) }
    let posts = [alice, bob].map { $0.sign(createdAt: 1_000, kind: 1, tags: tags, content: "words") }
    let (model, sync) = try await opened(posts, .hashtag("tag0"))
    await sync.setAuthors([me.publicKey])
    let run = Task { await model.run() }
    defer { run.cancel() }
    try await own(sync, 1).find(nil, floor: 500)
    let source = try await list(model)
    func shown() -> [HomeMute] { posts.compactMap { source.post(HomeTimelineSource.rowID($0.id))?.mute } }
    func pull(finding list: Event? = nil) async {
      if let list { store.add([list]) }
      source.refresh()
      await eventually { !source.isRefreshing }
    }
    #expect(shown() == [.none, .none])
    await pull(finding: follows(alice, second: 1))
    #expect(shown() == [.none, .folded(.manyHashtags)])
    var settings = model.session.settings
    for (folding, mute) in [(SyncSettings.SpamFolding.off, HomeMute.none), (.standard, .folded(.manyHashtags))] {
      settings.spamFolding = folding
      try await model.session.apply(settings)
      await pull()
      #expect(shown() == [.none, mute])
    }
    #expect(backend.syncs.count == 1, "the sync goes on")
    await pull(finding: follows(alice, bob, second: 2))
    #expect(shown() == [.none, .none])
  }
}
