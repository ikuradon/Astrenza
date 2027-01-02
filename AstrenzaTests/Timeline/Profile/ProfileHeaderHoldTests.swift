import Compose
import HomeTimeline
import NostrCrypto
import NostrKit
import SyncCore
import Synchronization
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// When a profile's header shows (docs/spec.md, "Profile"): a stored one waits for the newest, for a moment at most,
/// and one with nothing stored shows at once and says that it may still come.
@MainActor @Suite(.hangCap)
struct ProfileHeaderHoldTests {
  let harness = ProfileModelHarness(label: "profile-hold-alice")
  var alice: PublicKey { harness.alice.publicKey }

  func profile(_ name: String, at second: Int64) -> Event {
    harness.alice.sign(createdAt: second, kind: 0, content: #"{"name":"\#(name)"}"#)
  }

  func header(_ model: ProfileTimelineModel) -> ProfileHeader? {
    _ = harness.rows(model)
    guard case .profileHeader(let row) = model.replies?.row(harness.header)?.content else { return nil }
    return row.header
  }

  /// A model that runs on `store`, both of its questions asked and none answered.
  func waiting(
    on store: RecordingStore, _ test: (ProfileTimelineModel, FakeSync) async throws -> Void
  ) async throws {
    let (session, sync) = try await harness.session(store)
    await sync.setHoldQueries(true)
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually {
      let held = await sync.heldQueryCount
      return model.replies != nil && held == 2
    }
    try await test(model, sync)
  }

  @Test func aStoredProfileWaitsForTheNewestAndShowsItAtOnce() async throws {
    let store = RecordingStore([profile("Old", at: 10), harness.note(100)])
    try await waiting(on: store) { model, sync in
      #expect(model.shown == nil, "the old name showed while the relays were asked")
      // The store's batch of it is not needed: what the store holds at the answer counts.
      store.add([profile("New", at: 20)])
      await sync.finishQueries()
      await eventually { model.shown != nil }
      #expect(header(model)?.profile?.name == "New")
      #expect(header(model)?.isAwaited == false)
    }
  }

  @Test func aStoredProfileShowsWithoutAnAnswerWhenTheMomentIsOver() async throws {
    let over = Mutex(false)
    harness.backend.pullWait = { time in
      while time != ProfileTimelineModel.Times.header || !over.withLock(\.self) {
        if Task.isCancelled { return }
        await Task.yield()
      }
    }
    try await waiting(on: RecordingStore([profile("Old", at: 10)])) { model, _ in
      #expect(model.shown == nil)
      over.withLock { $0 = true }
      await eventually { model.shown != nil }
      #expect(header(model)?.profile?.name == "Old")
      #expect(header(model)?.isAwaited == true, "the follow count may still come")
    }
  }

  @Test func aProfileWithNothingStoredShowsAtOnceThatItMayStillCome() async throws {
    try await waiting(on: RecordingStore([harness.note(100)])) { model, sync in
      #expect(model.shown != nil)
      #expect(header(model)?.profile == nil && header(model)?.isAwaited == true)
      await sync.finishQueries()
      await eventually { header(model)?.isAwaited == false }
    }
  }

  /// The account changes its bio while it reads its profile: whoever wrote it looks for it. What another app wrote moves
  /// nothing under their eyes.
  @Test func aProfileWrittenHereHasItsHeightAtOnce() async throws {
    let key = FixtureData.writerKey
    func profile(_ bio: String, at second: Int64) throws -> Event {
      try key.sign(EventDraft(kind: 0, content: #"{"name":"Me","about":"\#(bio)"}"#, createdAt: second))
    }
    let store = RecordingStore([try profile("", at: 10)])
    harness.backend.timelineStore = store
    try harness.backend.keys.save(key, for: key.publicKey)
    let session = try AccountSession(account: key.publicKey, backend: harness.backend)
    await session.start()
    let sync = try #require(harness.backend.lastSync)
    await sync.setAnswerStore(store)
    let model = ProfileTimelineModel(session: session, author: key.publicKey)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.shown != nil && model.endsHandled == 1 && !model.newestRunning }
    let list = try #require(model.posts)
    let hold = FakeHold()
    hold.onScreen = true
    list.growthHold = hold
    func row() -> ProfileHeaderRow? {
      list.tick(now: 1)
      guard case .profileHeader(let row) = list.row(harness.header)?.content else { return nil }
      return row
    }
    let empty = try #require(row()).room
    list.restoredReferenceEnded(.touch)

    let elsewhere = try profile("Written elsewhere", at: 20)
    store.add([elsewhere])
    await sync.store([elsewhere])
    await eventually { row()?.header.about == "Written elsewhere" }
    #expect(row()?.room == empty)

    await sync.setNewest(.profile, .newest(elsewhere))
    let shown = ProfileFields(elsewhere)
    var edited = shown
    edited[.about] = "Written here"
    try await session.writer.saveProfile(edited, from: shown)
    let written = try #require(await sync.published.last)
    store.add([written])
    await sync.store([written])
    await eventually { row()?.room == .fitting(ProfileBio("Written here"), facts: 0) }
    withExtendedLifetime(hold) {}
  }
}
