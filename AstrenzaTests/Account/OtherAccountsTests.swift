import DebugTimelineWorld
import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

/// A tap on a post from another account of this device than the one shown (docs/spec.md, W10).
@MainActor @Suite(.hangCap)
struct OtherAccountsTests {
  let shown = FixtureData.key(201)
  let other = FixtureData.writerKey.publicKey
  let alice = TestSigner(label: "other-accounts-alice")
  let backend: AccountsBackend
  let post: Event

  init() throws {
    backend = AccountsBackend(author: alice.publicKey)
    post = alice.sign(createdAt: 100, kind: 1, content: "hello")
    backend.base.timelineStore = RecordingStore([post])
    backend.base.accounts = [shown, other]
    backend.currentAccount = shown
    for account in [shown, other] {
      backend.base.entries[account] = AccountListEntry(account: account, name: "other", canWrite: account == other)
    }
  }

  private func launched() async throws -> (AppModel, AccountWriter) {
    let model = AppModel(backend: backend)
    await model.launch()
    await model.refreshAccounts()
    await eventually { backend.events[other]?.last == .sends }
    return (model, try #require(model.tabs?.session.writer))
  }

  /// It is signed by that account and stored by its own sync, the only one it has, and its sender goes on with it.
  @Test func aReactionFromAnotherAccountIsItsOwn() async throws {
    try backend.base.keys.save(FixtureData.writerKey, for: other)
    let (model, writer) = try await launched()
    #expect(model.signingAccounts(besides: shown).map(\.account) == [other])
    model.carryOut(.react(to: post.id), as: other, for: writer)
    model.carryOut(.repost(post.id), as: other, for: writer)
    await eventually { backend.published.count == 2 && backend.events[other]?.last == .sends }
    #expect(backend.published.allSatisfy { $0.pubkey == other })
    #expect(Set(backend.published.map(\.kind)) == [6, 7])
    #expect(!writer.activity.isReacted(post.id), "the heart of the account shown is filled")
    await eventually { model.guests.isEmpty && model.closing.isEmpty }
    #expect(backend.doubled.isEmpty && model.problem == nil)
    #expect(model.tabs?.session.account == shown)
  }

  /// The composer is the other account's: its text, its draft and its post.
  @Test func aReplyFromAnotherAccountIsWrittenInItsOwnComposer() async throws {
    try backend.base.keys.save(FixtureData.writerKey, for: other)
    // Its own store never saw the post.
    let (model, writer) = try await launched()
    model.carryOut(.reply(to: post.id), as: other, for: writer)
    await eventually { model.guestReply != nil }
    let reply = try #require(model.guestReply)
    backend.base.timelineStore = RecordingStore([])
    let composer = ComposerModel(writer: reply.guest.writer, place: reply.place)
    await composer.open()
    await composer.readSurroundings()
    guard case .post(let answered) = composer.subject else {
      Issue.record("the composer does not show the post")
      return
    }
    #expect(answered.id == post.id && composer.writer.account == other)
    composer.text = "a reply"
    await composer.post()
    #expect(composer.isPosted)
    model.guestReplyClosed()
    await eventually { model.closing.isEmpty && backend.events[other]?.last == .sends }
    let sent = try #require(backend.published.first)
    #expect(sent.pubkey == other && sent.content == "a reply" && backend.published.count == 1)
    #expect(sent.tags.contains { $0.name == "e" && $0.value == post.id.hex })
    #expect(backend.doubled.isEmpty)
  }

  /// Nobody taps for nothing: that the other account could not sign is said, with its name.
  @Test func aTapAnotherAccountCannotSignIsTold() async throws {
    let (model, writer) = try await launched()
    model.carryOut(.react(to: post.id), as: other, for: writer)
    await eventually { model.problem != nil }
    #expect(model.problem == .notDone(.readOnly, account: "other"))
    #expect(backend.published.isEmpty)
  }
}
