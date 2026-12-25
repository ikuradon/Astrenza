import CoreGraphics
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Sync
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The model of Mentions on the session's fake sync and its relays (`FakeSync.InboxRelay`), at a time the test sets.
@MainActor
final class MentionsHarness {
  static let day: Int64 = 86_400
  static let relays = (0..<9).compactMap { RelayURL("wss://relay.example.com/inbox-\($0)") }

  let me = TestSigner(label: "mentions-model-me")
  let alice = TestSigner(label: "mentions-model-alice")
  let bob = TestSigner(label: "mentions-model-bob")
  let backend = FakeBackend()
  let store: RecordingStore
  let session: AccountSession
  private let clock = Clock()
  private var frame = 0.0

  init(stored: [Event] = [], marks: MentionMarks? = nil) throws {
    store = RecordingStore(stored)
    let account = me.publicKey
    if let marks { backend.marks.saveMentionMarks(marks, of: account) }
    backend.timelineStore = store
    backend.waitsForNoOtherRelay()
    session = try AccountSession(account: me.publicKey, backend: backend)
  }

  var saved: MentionMarks { backend.marks.mentionMarks(of: me.publicKey) ?? MentionMarks() }

  static func ago(_ seconds: Int64) -> Int64 { 1_800_000_000 - seconds }

  /// What one relay holds; one it did not say anything about holds nothing.
  static func holds(_ posts: [Event], _ sync: FakeSync, on relay: RelayURL = relays[0]) async {
    await sync.setInbox(relay) { $0.posts = posts }
  }

  static func mention(_ second: Int64, by author: TestSigner, of person: TestSigner) -> Event {
    author.sign(createdAt: second, kind: 1, tags: [["p", person.publicKey.hex]], content: "note \(second)")
  }

  func pass(_ seconds: Int64) { clock.now += seconds }

  /// Apart from the harness: a look can still run when the test ended.
  private final class Clock {
    var now: Int64 = 1_800_000_000
  }

  /// A session whose relays are known, and the model for it, not running yet.
  func launch(relays: [RelayURL] = [MentionsHarness.relays[0]], mobileData: Bool = false) async throws -> (
    MentionsTimelineModel, FakeSync
  ) {
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    var found = DiscoveryResult(account: me.publicKey)
    found.ownReadRelays = relays
    found.routes[alice.publicKey] = AuthorRoute(
      author: alice.publicKey, relays: [FakeSync.pageRelay].compactMap(\.self), source: .relayList)
    let summary = AccountSummary(found)
    await sync.publish {
      $0.discovery.phase = .finished
      $0.discovery.account = summary
      $0.mobileData = mobileData
    }
    return (MentionsTimelineModel(session: session, clock: { [clock] in clock.now }), sync)
  }

  /// Runs the model until the look of its launch ended.
  func running(_ model: MentionsTimelineModel, _ sync: FakeSync, questions: Int = 1) async -> Task<Void, Never> {
    let task = Task { await model.run() }
    await settled(model, sync, questions: questions)
    return task
  }

  /// Until the model asked `questions` in all and heard their ends.
  func settled(_ model: MentionsTimelineModel, _ sync: FakeSync, questions: Int) async {
    await eventually {
      await sync.postQueries.count >= questions && model.source != nil && model.looking == nil && !model.olderRunning
    }
  }

  /// The entries the list shows after a tick, by their time.
  func rows(_ model: MentionsTimelineModel) -> [Int64] {
    guard let source = model.source else { return [] }
    frame += 1.0 / 60
    source.tick(now: frame)
    return source.rowIDs.compactMap { source.post($0)?.createdAt }
  }

  /// A pull, until it ended.
  func pull(_ model: MentionsTimelineModel) async {
    model.source?.refresh()
    await eventually { model.source?.isRefreshing == false }
  }

  /// The reader comes to the end row, and what it loads arrives.
  func loadOlder(_ model: MentionsTimelineModel) async {
    _ = rows(model)
    frame += 1.0 / 60
    model.source?.readerComes(now: frame)
    await eventually { model.source?.profile?.end != .loading }
  }
}

/// A list on screen with its first row in view.
final class TopInView: TimelineRowPlacement {
  func rulerOffset(of id: TimelineRowID) -> CGFloat? { 0 }
  func shows(_ id: TimelineRowID, atRulerOffset offset: CGFloat) -> Bool { true }
}
