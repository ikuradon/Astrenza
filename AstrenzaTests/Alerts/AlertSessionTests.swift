import AccountKeys
import AlertCore
import Compose
import DirectMessages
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
  func opened(_ app: AppModel) async throws -> (tabs: AccountTabsModel, end: () -> Void) {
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

  /// The account's app over one relay, which has `records` as the account's store does.
  func backend(
    _ files: LiveAccountBackendTests, on url: RelayURL, _ records: [Event], paths: FakePaths,
    keys: any AccountKeyStore = InMemoryAccountKeyStore()
  ) throws -> (LiveAccountBackend, AnsweringRelays) {
    let network = AnsweringRelays([FakeRelay(config: FakeRelayConfig(url: url), events: records)])
    let backend = LiveAccountBackend(
      defaults: try #require(UserDefaults(suiteName: files.suite)), directory: files.directory, caches: files.caches,
      keys: keys, connections: InMemorySignerConnectionStore(), wallets: files.wallets, vaults: files.vaults,
      environment: network.environment, paths: paths)
    backend.currentAccount = me.publicKey
    _ = try backend.store(for: me.publicKey).insert(
      records.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
    var settings = SyncSettings()
    settings.bootstrapRelays = [url.string]
    try backend.save(settings, for: me.publicKey)
    return (backend, network)
  }

  /// A message of the friend's, written and sent at that second.
  func message(at time: Int64) async throws -> Event {
    let text = try DirectMessage(
      "hello", to: Conversation([me.publicKey], without: friend.publicKey), by: friend.publicKey, createdAt: time)
    let seal = try await friend.sign(GiftWrap.seal(text, for: me.publicKey, by: friend, now: time))
    return try GiftWrap.wrap(seal, for: me.publicKey, now: time)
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
    let paths = FakePaths()
    let (backend, network) = try backend(files, on: url, records, paths: paths)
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

  /// The messages of the account shown have one box, which its tab holds: the look opens what came with that one.
  @Test func aMessageIsNewInTheTabThatIsOpen() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let now = Int64(Date.now.timeIntervalSince1970)
    let url = RelayURL("wss://relay.example.com")
    let records = [
      me.sign(createdAt: now - 9_000, kind: 10_002, tags: [["r", url.string]], content: ""),
      me.sign(createdAt: now - 9_000, kind: 10_050, tags: [["relay", url.string]], content: ""),
      me.sign(createdAt: now - 9_000, kind: 3, tags: [["p", friend.publicKey.hex]], content: ""),
      friend.sign(createdAt: now - 9_000, kind: 10_002, tags: [["r", url.string]], content: ""),
      friend.sign(createdAt: now - 800, kind: 1, content: "from before"),
    ]
    let (paths, keys) = (FakePaths(), InMemoryAccountKeyStore())
    try keys.save(me.accountKey, for: me.publicKey)
    let (backend, network) = try backend(files, on: url, records, paths: paths, keys: keys)
    let box = MessageBox(
      account: me.publicKey, store: try backend.store(for: me.publicKey), vault: files.vaults.vault(for: me.publicKey),
      now: { now - 3_600 })
    try await box.load()
    await box.close()

    let app = AppModel(backend: backend)
    let (tabs, end) = try await opened(app)
    defer { end() }
    let messages = Task { await tabs.runMessages() }
    defer { messages.cancel() }
    await eventually { tabs.messages.isLoaded && !tabs.session.ownActivity.follows.isEmpty }
    paths.isLost()
    await eventually { tabs.session.state.paused != nil }

    let wrap = try await message(at: now - 5)
    network.store([wrap], on: url)
    AlertBooks(backend: backend).change(me.publicKey, at: now) { book in
      var choices = book.choices
      choices.kinds = [.message]
      book.choose(choices, at: now - 60)
    }
    let told = Recorded<[Alert]>([])
    await AlertCheck(backend: backend, app: { app }, now: { now }).run { told.value += $1 }
    #expect(told.value.map(\.event) == [wrap.id] && told.value.map(\.kind) == [.message])
    #expect(tabs.messages.unread == 1)
    await tabs.messages.close(isLeft: true)
    await tabs.session.stop()
  }
}
