import DebugTimelineWorld
import NostrKit
import Store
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

  /// The composer for a reply from the other account, which has the text.
  private func reply(_ text: String, by model: AppModel, _ writer: AccountWriter) async throws -> ComposerModel {
    model.carryOut(.reply(to: post.id), as: other, for: writer)
    await eventually { model.guestReply != nil }
    let reply = try #require(model.guestReply)
    let composer = ComposerModel(writer: reply.guest.writer, place: reply.place)
    await composer.open()
    composer.text = text
    return composer
  }

  /// As its sheet goes.
  private func close(_ composer: ComposerModel, of model: AppModel) {
    model.guestReplyCloses()
    composer.close()
    model.guestReplyClosed()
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
    close(composer, of: model)
    await eventually { model.closing.isEmpty && backend.events[other]?.last == .sends }
    let sent = try #require(backend.published.first)
    #expect(sent.pubkey == other && sent.content == "a reply" && backend.published.count == 1)
    #expect(sent.tags.contains { $0.name == "e" && $0.value == post.id.hex })
    #expect(backend.doubled.isEmpty)
  }

  /// The answered post stays with the draft: the account goes on with it from its own list, in a session that got it from
  /// nobody.
  @Test func aReplyLeftAsADraftIsPostedFromTheListOfItsAccount() async throws {
    try backend.base.keys.save(FixtureData.writerKey, for: other)
    backend.timelineStores[other] = try GRDBStore()
    let (model, writer) = try await launched()
    close(try await reply("a reply", by: model, writer), of: model)
    await model.switchTo(other)
    let own = try #require(model.tabs?.session.writer)
    await eventually { own.sync != nil }
    let list = ComposerDraftList(writer: own, besides: .newPost)
    await list.read()
    let entry = try #require(list.entries.first)
    #expect(entry.text == "a reply" && entry.person != nil)
    let composer = ComposerModel(writer: own, place: entry.place)
    await composer.open()
    await composer.post()
    #expect(composer.isPosted && composer.problem == nil)
    let sent = try #require(backend.published.first)
    #expect(sent.pubkey == other && sent.tags.contains { $0.name == "e" && $0.value == post.id.hex })
    // One of a post that is not here says so.
    let gone = ComposerModel(writer: own, place: .reply(to: alice.sign(createdAt: 101, kind: 1, content: "gone").id))
    await gone.open()
    gone.text = "another"
    await gone.post()
    #expect(gone.problem == .postGone && backend.published.count == 1)
  }

  /// On a full device a draft is only in the app's memory. It is said with the account's name, stays when nothing of the
  /// account runs any more, and is stored once there is room.
  @Test func aDraftThatCouldNotBeSavedOutlivesItsComposer() async throws {
    try backend.base.keys.save(FixtureData.writerKey, for: other)
    backend.base.texts.setRoom(0)
    let (model, writer) = try await launched()
    close(try await reply("a reply", by: model, writer), of: model)
    await eventually { model.problem != nil }
    #expect(model.problem == .notDone(.draftNotKept, account: "other"))
    model.problem = nil
    await model.switchTo(other)
    let own = try #require(model.tabs?.session.writer)
    #expect(await own.draft(at: .reply(to: post.id)).posts.map(\.text) == ["a reply"])
    // It was said, and nothing was written since.
    await model.switchTo(shown)
    await eventually { model.closing.isEmpty }
    #expect(model.problem == nil)
    backend.base.texts.setRoom(1)
    backend.draftKeepers.retry()
    let kept = backend.base.texts
    await eventually { kept.draft(at: .reply(to: post.id), account: other)?.posts.first?.text == "a reply" }
  }

  /// Nor does it come back with an account that was removed.
  @Test func aDraftThatCouldNotBeSavedGoesWithItsAccount() async throws {
    try backend.base.keys.save(FixtureData.writerKey, for: other)
    backend.base.texts.setRoom(0)
    let (model, writer) = try await launched()
    close(try await reply("a reply", by: model, writer), of: model)
    await eventually { model.problem != nil }
    #expect(backend.draftKeepers.targets(of: other) == [post.id])
    await model.remove(other)
    #expect(backend.accounts == [shown] && backend.draftKeepers.targets(of: other).isEmpty)
    let again = AccountWriter(account: other, activity: OwnActivityModel(account: other), backend: backend)
    #expect(await again.draft(at: .reply(to: post.id)).isEmpty)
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
