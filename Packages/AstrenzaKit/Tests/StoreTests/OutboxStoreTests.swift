import Compose
import Foundation
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import Store

struct OutboxStoreTests {
  static let account = TestSigner(label: "outbox-store-account")

  static func written(_ second: Int64, by signer: TestSigner = account) throws -> (VerifiedEvent, OutboxEntry) {
    let event = try #require(
      VerifiedEvent(verifying: signer.sign(createdAt: second, kind: 1, content: "written \(second)")))
    let relay = OutboxRelay(relay: RelayURL("wss://outbox-store.example"))
    return (event, OutboxEntry(event: event.event, createdAt: second, relays: [relay], isPlanned: true))
  }

  /// The event and its entry are one write: when the entry cannot be written, no event is left that nobody sends.
  @Test func anEventWithoutItsEntryIsNotStored() throws {
    let store = try GRDBStore()
    let (event, entry) = try Self.written(10)
    try store.database.write { db in
      try db.execute(
        sql: "CREATE TRIGGER full BEFORE INSERT ON outbox BEGIN SELECT RAISE(ABORT, 'disk full'); END")
    }
    #expect(throws: DatabaseError.self) { try store.insert(event, outbox: entry, dropping: []) }
    #expect(try store.event(id: event.id) == nil)
  }

  /// Also when the retention pass does not name the account that wrote it.
  @Test func retentionKeepsAnEventInTheOutbox() throws {
    let store = try GRDBStore()
    let (waiting, entry) = try Self.written(10)
    let (done, _) = try Self.written(11)
    _ = try store.insert(waiting, outbox: entry, dropping: [])
    _ = try store.insert([done], from: nil)
    let report = try store.evict(RetentionPolicy(before: 100, accounts: []))
    #expect(report.evicted == [done.id])
    #expect(try store.event(id: waiting.id) != nil)
  }

  @Test func draftsAreKeptPerAccountAndPlace() throws {
    let store = try GRDBStore()
    let account = Self.account.publicKey
    let (post, _) = try Self.written(10)
    let reply = DraftPlace.reply(to: post.id)
    try store.saveDraft("a new post", at: .newPost, account: account)
    try store.saveDraft("a first answer", at: reply, account: account)
    try store.saveDraft("an answer \u{1F431}\n", at: reply, account: account)
    #expect(try store.draft(at: .newPost, account: account) == "a new post")
    #expect(try store.draft(at: reply, account: account) == "an answer \u{1F431}\n")
    #expect(try store.draft(at: reply, account: TestSigner(label: "outbox-store-other").publicKey) == nil)
    try store.removeDraft(at: reply, account: account)
    try store.saveDraft("", at: .newPost, account: account)
    #expect(try store.draft(at: reply, account: account) == nil)
    #expect(try store.draft(at: .newPost, account: account) == nil, "an empty text is no draft")
  }

  /// What the text does not say is kept with it: whom its names stand for, and that it is covered.
  @Test func aDraftKeepsItsPeopleAndItsWarning() throws {
    let store = try GRDBStore()
    let account = Self.account.publicKey
    var draft = ThreadDraft(PostDraft("@Somebody", contentWarning: ""))
    _ = draft[0].mention(account, named: "Somebody", shortKey: "npub1")
    try store.saveDraft(draft, at: .newPost, account: account)
    #expect(try store.draft(at: .newPost, account: account) == draft)
    #expect(try store.draftCount(account: account) == 1)
    // As the app wrote one before.
    try store.saveAccountSettings(
      Data(#"{"text":"older"}"#.utf8), name: DraftPlace.newPost.settingsName, account: account)
    #expect(try store.draft(at: .newPost, account: account) == "older")
  }

  /// New posts that were put aside are drafts of their own.
  @Test func theListHasEveryDraft() throws {
    let store = try GRDBStore()
    let account = Self.account.publicKey
    let (post, _) = try Self.written(10)
    var thread: ThreadDraft = "one"
    thread.add(after: 0)
    thread[1].text = "two"
    let kept: [DraftPlace: ThreadDraft] = [
      .newPost: "a new post", .another(UUID()): "another one", .another(UUID()): thread,
      .reply(to: post.id): "an answer",
      .quote(of: post.id): "look",
    ]
    for (place, draft) in kept { try store.saveDraft(draft, at: place, account: account) }
    try store.saveAccountSettings(Data("{}".utf8), name: "draft/reply/none", account: account)
    try store.saveAccountSettings(Data("no draft".utf8), name: "other", account: account)
    let listed = try store.drafts(account: account)
    #expect(Dictionary(uniqueKeysWithValues: listed.map { ($0.place, $0.draft) }) == kept)
    #expect(listed.allSatisfy { ($0.savedAt ?? 0) > 1_700_000_000 })
  }
}
