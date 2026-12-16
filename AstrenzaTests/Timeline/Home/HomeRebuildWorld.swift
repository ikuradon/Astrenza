import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Sync
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// What the rebuild tests share: a home sync launched from a stored result with alice and bob as its authors, stored
/// posts of several heights, and the swaps of a background discovery's result (decision 0002, "Launch from the stored
/// discovery snapshot").
@MainActor
struct HomeRebuildWorld {
  let backend = FakeBackend()
  let alice = TestSigner(label: "rebuild-alice")
  let bob = TestSigner(label: "rebuild-bob")
  let carol = TestSigner(label: "rebuild-carol")

  /// A post of `words` words: rows of several heights.
  func note(_ signer: TestSigner, _ second: Int64, words: Int = 8) -> Event {
    let text = (0..<words).map { "word\($0 + 1)" }.joined(separator: " ")
    return signer.sign(createdAt: second, kind: 1, content: "note \(second): \(text)")
  }

  func profile(_ signer: TestSigner, _ second: Int64, _ name: String) -> Event {
    signer.sign(createdAt: second, kind: 0, content: "{\"name\":\"\(name)\"}")
  }

  /// Post `index` (1...60) of the sixty alice and bob posted, 100 s apart.
  func shownNote(_ index: Int) -> Event {
    note(index % 2 == 0 ? alice : bob, Int64(index) * 100, words: 6 + (index * 7) % 40)
  }

  /// Post `index` (1...20) of the twenty carol posted between them (followed only after a swap).
  func joiningNote(_ index: Int) -> Event {
    note(carol, Int64(index) * 300 + 50, words: 10 + index % 5 * 9)
  }

  func stored() -> [Event] {
    (1...60).map(shownNote) + (1...20).map(joiningNote)
  }

  /// A session whose home sync started from a stored result, with alice and bob as its authors.
  func homeSession() async throws -> (AccountSession, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start(snapshot: true)
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey, bob.publicKey])
    await sync.publish(AccountSessionLaunchTests.fromSnapshot)
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    return (session, sync)
  }

  /// The background discovery's result changed the follows to `authors` (by default alice, bob and carol): the session
  /// counts a follows swap.
  func swap(_ session: AccountSession, _ sync: FakeSync, to authors: [TestSigner]? = nil) async {
    let swaps = session.followsSwaps
    await sync.setAuthors((authors ?? [alice, bob, carol]).map(\.publicKey))
    await sync.publish {
      $0.discovery.background = nil
      $0.discovery.source = .discovery
      $0.discovery.changes += 1
      $0.discovery.followsChanges += 1
    }
    await eventually { session.followsSwaps == swaps + 1 }
  }

  /// Runs the model as Home's task does (`.task(id: homeStarts)`), until its first source shows.
  func running(_ model: HomeTimelineModel) async -> (Task<Void, Never>, HomeTimelineSource?) {
    let task = Task { await model.run() }
    await eventually { model.source != nil }
    return (task, model.source)
  }

  /// Home's tabs on a session whose home sync started, run as the view runs them (`HomeRunDriver`), with the timeline
  /// shown (`onScreen`) or not, its frames stepped by the test, on a `RecordingStore` of the stored posts.
  func home(
    onScreen: Bool, gaps: [ClosedRange<Int64>] = [], configure: (HomeTimelineModel) -> Void = { _ in }
  ) async throws -> ShownHome {
    let store = RecordingStore(stored())
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    await sync.publish { $0.gaps = gaps }
    let tabs = AccountTabsModel(session: session)
    let model = tabs.home
    model.startFrames = { _ in }
    model.now = { 1 }
    model.nextFrame = { await Task.yield() }
    configure(model)
    if onScreen { model.appeared() }
    let driver = HomeRunDriver(tabs: tabs)
    await eventually { model.source != nil }
    let shown = try #require(model.source)
    shown.tick(now: 1)
    return ShownHome(driver: driver, sync: sync, shown: shown)
  }

  /// A model whose frames the test steps: no display link, and the rebuilt list's first page applies at the
  /// simulation's clock.
  func steppedModel(_ session: AccountSession) -> HomeTimelineModel {
    let model = HomeTimelineModel(session: session)
    model.startFrames = { _ in }
    model.now = { ContainerSimulation.startTime }
    model.nextFrame = { await Task.yield() }
    return model
  }
}

/// How Home leaves the screen or is pulled, which a follows swap waits for.
enum HomeRebuildTrigger: String, CaseIterable, Sendable, CustomTestStringConvertible {
  /// Another tab or a pushed screen: Home disappears.
  case leaving
  /// The app goes to the background.
  case background
  /// A pull to refresh on the shown list.
  case pull

  var testDescription: String { rawValue }

  @MainActor func fire(on model: HomeTimelineModel, shown: HomeTimelineSource) {
    switch self {
    case .leaving: model.disappeared()
    case .background: model.sceneChanged(background: true)
    case .pull: shown.refresh()
    }
  }
}
