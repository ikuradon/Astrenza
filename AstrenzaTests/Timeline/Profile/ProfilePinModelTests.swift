import HomeTimeline
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// A profile's pinned posts on the session's sync: those the device lacks are asked for by id, once for each opening and
/// pull, and the "Pinned" screen shows the ones behind the newest.
@MainActor @Suite(.hangCap)
struct ProfilePinModelTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "pin-model-alice")

  func pinned(_ model: ProfileTimelineModel) -> HomePost? {
    model.posts?.tick(now: 1)
    return model.posts?.post(HomeTimelineSource.pinRowID)
  }

  /// It may be somebody else's, and go when they delete it.
  @Test func aPinTheDeviceLacksIsAskedForOnceAndTheOthersShowOnTheirScreen() async throws {
    let posts = [300, 200].map { alice.sign(createdAt: $0, kind: 1, content: "note \($0)") }
    let bob = TestSigner(label: "pin-model-bob")
    let old = bob.sign(createdAt: 5, kind: 1, content: "an old one")
    let nowhere = alice.sign(createdAt: 4, kind: 1, content: "no relay has it")
    let list = alice.sign(
      createdAt: 400, kind: PinList.kind,
      tags: [posts[1], old, nowhere].map { ["e", $0.id.hex, "", $0.pubkey.hex] }, content: "")
    let store = RecordingStore(posts + [list])
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    await sync.setHeldNotes([old])

    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    var opened = 0
    model.openPage = { if $0 == .pins { opened += 1 } }
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { pinned(model)?.repostedPost?.id == old.id }
    #expect(pinned(model)?.morePins == 1)
    #expect(await sync.noteLookups.map { Set($0.ids) } == [[.id(old.id), .id(nowhere.id)]])
    #expect(await sync.noteLookups.allSatisfy { !$0.tapped })

    model.posts?.perform(.showPage(.pins))
    #expect(opened == 1)
    let others = PinnedPostsModel(session: session, author: alice.publicKey)
    let reading = Task { await others.run() }
    defer { reading.cancel() }
    await eventually { others.source.pins == [posts[1].id] }

    let deletion = bob.sign(createdAt: 500, kind: 5, tags: [["e", old.id.hex]], content: "")
    store.add([deletion])
    await sync.store([deletion])
    await eventually { pinned(model)?.repostedPost?.id == posts[1].id && others.source.pins.isEmpty }
  }

  /// The account pins a post of its own while its profile is read: whoever tapped looks for it, so it does not wait.
  @Test func aPostPinnedHereShowsAtOnce() async throws {
    let key = FixtureData.writerKey
    let post = try key.sign(EventDraft(kind: 1, content: "mine", createdAt: 300))
    let store = RecordingStore([post])
    backend.timelineStore = store
    try backend.keys.save(key, for: key.publicKey)
    let session = try AccountSession(account: key.publicKey, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    let model = ProfileTimelineModel(session: session, author: key.publicKey)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.endsHandled == 1 && !model.newestRunning }
    let list = try #require(model.posts)
    let hold = FakeHold()
    hold.onScreen = true
    list.growthHold = hold
    #expect(pinned(model) == nil)
    list.restoredReferenceEnded(.touch)

    await sync.setNewest(.pins, .none)
    await session.writer.setPinned(post.id, by: key.publicKey, true)
    let written = try #require(await sync.published.last)
    store.add([written])
    await sync.store([written])
    await eventually { pinned(model)?.repostedPost?.id == post.id }
    withExtendedLifetime(hold) {}
  }

  /// The profile says so: the pin shows there though nobody else sees it. A post that was not sent says so in its row.
  @Test func onlyPinsThatNoRelayTookAreSaidOnTheProfile() throws {
    let key = FixtureData.writerKey
    let writer = AccountWriter(
      account: key.publicKey, activity: OwnActivityModel(account: key.publicKey), backend: backend)
    func follow(_ event: Event, _ progress: OutboxRelay.Progress) {
      let entry = OutboxEntry(
        event: event, createdAt: 400, relays: [OutboxRelay(relay: FixtureData.relays[0], progress: progress)],
        isPlanned: true)
      writer.follow([event.id: OutboxItem(entry)])
    }
    let post = try key.sign(EventDraft(kind: 1, content: "mine", createdAt: 300))
    let pins = try key.sign(EventDraft(kind: PinList.kind, content: "", tags: [["e", post.id.hex]], createdAt: 400))
    follow(post, .refused)
    #expect(!writer.unsent.isEmpty && !writer.hasUnsentPins)
    follow(pins, .waiting)
    #expect(!writer.hasUnsentPins)
    follow(pins, .refused)
    #expect(writer.hasUnsentPins)
  }

  /// The person pinned something since. A pull brings it, though their lists come after their newest posts: it ends only
  /// then, and the pin goes in under the reader's eyes. The newest posts alone do not put one in.
  @Test func aPullShowsThePinItsOwnQueryBrings() async throws {
    let posts = [300, 200].map { alice.sign(createdAt: $0, kind: 1, content: "note \($0)") }
    let store = RecordingStore(posts)
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.endsHandled == 1 && !model.newestRunning }
    let list = try #require(model.posts)
    let hold = FakeHold()
    hold.onScreen = true
    list.growthHold = hold
    #expect(pinned(model) == nil)
    list.restoredReferenceEnded(.touch)

    await sync.setHoldListQueries(true)
    await sync.setOtherAnswers([
      FakeSync.QueryAnswer(events: [
        alice.sign(createdAt: 400, kind: PinList.kind, tags: [["e", posts[1].id.hex]], content: "")
      ])
    ])
    list.refresh()
    await eventually {
      let held = await sync.heldQueryCount
      return held == 1 && model.endsHandled == 2 && !model.newestRunning
    }
    #expect(pinned(model) == nil && list.isRefreshing)
    await sync.finishQueries()
    await eventually { !list.isRefreshing }
    #expect(pinned(model)?.repostedPost?.id == posts[1].id)
    withExtendedLifetime(hold) {}
  }
}
