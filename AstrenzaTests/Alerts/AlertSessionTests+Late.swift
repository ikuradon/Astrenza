import AccountKeys
import AlertCore
import Compose
import DirectMessages
import Foundation
import NostrKit
import RelayCore
import Store
import Testing
import TimelineSources

@testable import Astrenza

/// What reaches a relay long after its date, while iOS lets the app look for news now and then.
extension AlertSessionTests {
  private static let day: Int64 = 86_400

  /// The account's app closed since `closed`, when its relay was asked for `kinds` last.
  private func closedApp(
    _ files: LiveAccountBackendTests, on url: RelayURL, since closed: Int64, askedFor kinds: [Int],
    keys: any AccountKeyStore = InMemoryAccountKeyStore()
  ) throws -> (LiveAccountBackend, AnsweringRelays) {
    let records = [
      me.sign(createdAt: closed - 9_000, kind: 10_002, tags: [["r", url.string]], content: ""),
      me.sign(createdAt: closed - 9_000, kind: 10_050, tags: [["relay", url.string]], content: ""),
      me.sign(createdAt: closed - 9_000, kind: 3, tags: [["p", friend.publicKey.hex]], content: ""),
      friend.sign(createdAt: closed - 9_000, kind: 10_002, tags: [["r", url.string]], content: ""),
      friend.sign(createdAt: closed - 800, kind: 1, content: "from before"),
    ]
    let (backend, network) = try backend(files, on: url, records, paths: FakePaths(), keys: keys)
    let asked = Filter(kinds: kinds, tagValues: ["p": [me.publicKey.hex]]).shape
    let store = try backend.store(for: me.publicKey)
    try store.recordFilterShape(asked, relay: url, account: me.publicKey)
    try store.recordCompleted(
      CoverageInterval(relay: url, shape: asked, since: 0, until: closed), account: me.publicKey)
    return (backend, network)
  }

  private func look(_ backend: LiveAccountBackend, at time: Int64) async -> [EventID] {
    let told = Recorded<[EventID]>([])
    await AlertCheck(backend: backend, app: { nil }, now: { time }).run { told.value += $1.map(\.event) }
    return told.value
  }

  /// The relay got one reply after the look that asked for its hour, the other after the last look.
  @Test func aReplyThatCameLateIsToldAndIsInMentions() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let (now, day) = (Int64(Date.now.timeIntervalSince1970), Self.day)
    let url = RelayURL("wss://relay.example.com")
    let closed = now - 6 * day
    let (backend, network) = try closedApp(files, on: url, since: closed, askedFor: MentionsFeed.kinds)
    try #require(AlertBooks(backend: backend).book(of: me.publicKey, at: closed) != nil)
    try backend.mentionMarks(for: me.publicKey)
      .saveMentionMarks(MentionMarks(seen: .above(second: closed)), of: me.publicKey)
    let replies = [now - 5 * day, now - 5 * day + 60].map {
      friend.sign(createdAt: $0, kind: 1, tags: [["p", me.publicKey.hex]], content: "late")
    }
    #expect(await look(backend, at: now - 5 * day + 3_600) == [])
    network.store([replies[0]], on: url)
    try #require(await look(backend, at: now - 4 * day) == [replies[0].id])
    network.store([replies[1]], on: url)

    let (tabs, end) = try await opened(AppModel(backend: backend))
    defer { end() }
    let source = try #require(tabs.mentions.source)
    var frame = 1_000.0
    await eventually {
      frame += 1
      source.tick(now: frame)
      source.showWaitingRows()
      return replies.allSatisfy { source.rowIDs.contains(HomeTimelineSource.rowID($0.id)) }
    }
    await tabs.session.stop()
  }

  /// Written while its writer was offline: it is dated days before the relay had it, by up to two more for being a
  /// message.
  @Test func aMessageThatCameLateIsToldAndIsInItsTab() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let (now, day) = (Int64(Date.now.timeIntervalSince1970), Self.day)
    let url = RelayURL("wss://relay.example.com")
    let keys = InMemoryAccountKeyStore()
    try keys.save(me.accountKey, for: me.publicKey)
    let closed = now - 11 * day / 5
    let (backend, network) = try closedApp(files, on: url, since: closed, askedFor: [GiftWrap.kind], keys: keys)
    let box = MessageBox(
      account: me.publicKey, store: try backend.store(for: me.publicKey), vault: files.vaults.vault(for: me.publicKey),
      now: { now - 10 * day })
    try await box.load()
    await box.close()
    AlertBooks(backend: backend).change(me.publicKey, at: now) { book in
      var choices = book.choices
      choices.kinds = [.message]
      book.choose(choices, at: now - 10 * day)
    }
    let wrap = try await message(at: now - 51 * day / 10)
    network.store([wrap], on: url)
    try #require(await look(backend, at: now - day) == [wrap.id])

    let (tabs, end) = try await opened(AppModel(backend: backend))
    defer { end() }
    let messages = Task { await tabs.runMessages() }
    defer { messages.cancel() }
    await eventually { tabs.messages.unread == 1 }
    await tabs.messages.close(isLeft: true)
    await tabs.session.stop()
  }
}
