import AccountKeys
import FakeRelay
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import Sync
import Testing

@testable import Astrenza
@testable import TimelineSources

/// A look for news while the app is alive in the background, its sync paused.
@MainActor @Suite(.hangCap)
struct AlertSessionTests {
  let me = TestSigner(label: "alerts-session-me")
  let friend = TestSigner(label: "alerts-session-friend")

  /// The app in front, with Home and Mentions as its views run them until `end`.
  private func opened(_ app: AppModel) async throws -> (tabs: AccountTabsModel, end: () -> Void) {
    await app.launch()
    let tabs = try #require(app.tabs)
    tabs.home.startFrames = { _ in }
    let home = HomeRunDriver(tabs: tabs)
    await eventually { tabs.home.source != nil }
    let mentions = Task { await tabs.runMentions() }
    await eventually { tabs.mentions.source != nil }
    return (
      tabs,
      {
        home.stop()
        mentions.cancel()
      }
    )
  }

  /// The store takes an event once: without a word from the look, no relay would ever bring the reply to the lists that
  /// are open.
  @Test func whatALookStoresShowsInTheListsThatAreOpen() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let now = Int64(Date.now.timeIntervalSince1970)
    let url = RelayURL("wss://relay.example.com")
    let mine = me.sign(createdAt: now - 900, kind: 1, content: "my post")
    let records = [
      me.sign(createdAt: now - 9_000, kind: 10_002, tags: [["r", url.string]], content: ""),
      me.sign(createdAt: now - 9_000, kind: 3, tags: [["p", friend.publicKey.hex]], content: ""),
      friend.sign(createdAt: now - 9_000, kind: 10_002, tags: [["r", url.string]], content: ""),
      mine, friend.sign(createdAt: now - 800, kind: 1, content: "from before"),
    ]
    let network = AnsweringRelays([FakeRelay(config: FakeRelayConfig(url: url), events: records)])
    let paths = FakePaths()
    let backend = LiveAccountBackend(
      defaults: try #require(UserDefaults(suiteName: files.suite)), directory: files.directory, caches: files.caches,
      keys: InMemoryAccountKeyStore(), connections: InMemorySignerConnectionStore(), wallets: files.wallets,
      vaults: files.vaults, environment: network.environment, paths: paths)
    backend.currentAccount = me.publicKey
    _ = try backend.store(for: me.publicKey).insert(
      records.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
    var settings = SyncSettings()
    settings.bootstrapRelays = [url.string]
    try backend.save(settings, for: me.publicKey)
    try backend.mentionMarks(for: me.publicKey)
      .saveMentionMarks(MentionMarks(seen: .above(second: now - 600)), of: me.publicKey)

    let app = AppModel(backend: backend)
    let (tabs, end) = try await opened(app)
    defer { end() }
    // As in the background: the sync asks nobody.
    paths.isLost()
    await eventually { tabs.session.state.paused != nil }

    let reply = friend.sign(
      createdAt: now - 5, kind: 1, tags: [["e", mine.id.hex, "", "root"], ["p", me.publicKey.hex]], content: "late")
    network.store([reply], on: url)
    try #require(AlertBooks(backend: backend).book(of: me.publicKey, at: now - 60) != nil)
    let told = Recorded<[EventID]>([])
    await AlertCheck(backend: backend, app: { app }, now: { now }).run { told.value += $1.map(\.event) }
    #expect(told.value == [reply.id])

    let row = HomeTimelineSource.rowID(reply.id)
    var frame = 1_000.0
    for source in [try #require(tabs.home.source), try #require(tabs.mentions.source)] {
      await eventually {
        frame += 1
        source.tick(now: frame)
        source.showWaitingRows()
        return source.rowIDs.contains(row)
      }
    }
    await tabs.session.stop()
  }
}
