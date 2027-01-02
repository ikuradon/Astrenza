import AccountKeys
import Compose
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Sync
import SyncCore
import Testing
import TimelineSources

@testable import Astrenza

/// What the account writes on a tap (docs/spec.md, "Writing"), up to the sync that sends it.
@MainActor
struct AccountWriterTests {
  nonisolated static let signer = TestSigner(label: "writer")
  nonisolated static let account = signer.publicKey
  static let post = TestSigner(label: "writer-author").sign(createdAt: 1_700_000_000, kind: 1, content: "a post")

  let backend = FakeBackend()
  let sync = FakeSync()
  let activity = OwnActivityModel(account: account)
  let store = FixtureEventStore([post])

  func writer(withKey: Bool = true) async throws -> AccountWriter {
    backend.timelineStore = store
    if withKey { try backend.keys.save(Self.signer.accountKey, for: Self.account) }
    let writer = AccountWriter(
      account: Self.account, activity: activity, backend: backend, now: { 1_700_000_100 })
    await writer.attach(sync)
    return writer
  }

  @Test func aReadOnlyAccountSaysSoAndWritesNothing() async throws {
    let writer = try await writer(withKey: false)
    await writer.toggleReaction(to: Self.post.id)
    #expect(writer.problem == .readOnly)
    #expect(await sync.published.isEmpty)
    try await writer.addKey(Self.signer.accountKey)
    writer.problem = nil
    await writer.toggleReaction(to: Self.post.id)
    #expect(writer.problem == nil)
    #expect(await sync.published.count == 1)
  }

  @Test func theHeartFillsAndIsTakenBack() async throws {
    let writer = try await writer()
    await writer.toggleReaction(to: Self.post.id)
    #expect(activity.isReacted(Self.post.id))
    let reaction = try #require(await sync.published.first)
    #expect(reaction.kind == 7 && reaction.pubkey == Self.account)
    // The store has it before the next tap, as the sync's does.
    store.add([reaction])

    await writer.toggleReaction(to: Self.post.id)
    #expect(!activity.isReacted(Self.post.id))
    let deletion = try #require(await sync.published.last)
    #expect(deletion.kind == 5)
    #expect(deletion.tags(named: "e").map(\.value) == [reaction.id.hex])

    // Again within the same second.
    store.add([deletion])
    await writer.toggleReaction(to: Self.post.id)
    #expect(activity.isReacted(Self.post.id))
  }

  /// A second repost is a wish of its own, and never comes from a second tap; taking back takes back both.
  @Test func aPostIsRepostedAgainAndAllOfItIsTakenBack() async throws {
    let writer = try await writer()
    await writer.repost(Self.post.id)
    store.add(await sync.published)
    await writer.repost(Self.post.id)
    #expect(await sync.published.count == 1)
    await writer.repost(Self.post.id, again: true)
    let reposts = await sync.published
    #expect(reposts.map(\.kind) == [6, 6] && Set(reposts.map(\.id)).count == 2)
    store.add(reposts)
    await writer.undoRepost(of: Self.post.id)
    let deletion = try #require(await sync.published.last)
    #expect(deletion.kind == 5 && Set(deletion.tags(named: "e").map(\.value)) == Set(reposts.map(\.id.hex)))
    #expect(!activity.isReposted(Self.post.id))
  }

  /// A chip under the opened post: one emoji more, about that post, and a second tap takes back only that one.
  @Test func anEmojiIsTakenBackWithoutTheOthers() async throws {
    let writer = try await writer()
    let cat = ReactionEmoji(try #require(CustomEmoji(tag: ["emoji", "cat", "https://example.com/cat.png"])))
    await writer.toggleReaction(to: Self.post.id)
    // The second tap comes while the first is being carried out: two of one emoji, and one of another.
    let taps = [cat, cat, try #require(ReactionEmoji("🎉"))].map { emoji in
      Task { await writer.toggleReaction(to: Self.post.id, with: emoji) }
    }
    for tap in taps { await tap.value }
    let sent = await sync.published
    #expect(sent.map(\.content).sorted() == ["+", ":cat:", "🎉"])
    #expect(sent.allSatisfy { $0.tags(named: "e").map(\.value) == [Self.post.id.hex] && $0.pubkey == Self.account })
    let withCat = try #require(sent.first { $0.content == ":cat:" })
    #expect(withCat.tags(named: "emoji") == [["emoji", "cat", "https://example.com/cat.png"]])
    store.add(sent)

    await writer.toggleReaction(to: Self.post.id, with: cat)
    let deletion = try #require(await sync.published.last)
    #expect(deletion.kind == 5 && deletion.tags(named: "e").map(\.value) == [withCat.id.hex])
    #expect(activity.isReacted(Self.post.id) && !activity.emoji(on: Self.post.id).contains(cat))
    #expect(activity.emoji(on: Self.post.id).count == 2)
  }

  /// The heart shows at the tap; one that could not be sent is empty again, and says why.
  @Test func aReactionThatFailsEmptiesTheHeartAgain() async throws {
    let writer = try await writer()
    await sync.failPublishing(with: .noWriteRelays)
    let tap = Task { await writer.toggleReaction(to: Self.post.id) }
    while !activity.isReacted(Self.post.id), writer.problem == nil { await Task.yield() }
    #expect(activity.isReacted(Self.post.id), "the heart waited for the relays")
    await tap.value
    #expect(!activity.isReacted(Self.post.id))
    #expect(writer.problem == .noWriteRelays)
  }

  /// The account is left right after the tap: the reaction is with the sync before that stops, and no tap begins then.
  @Test func aHeartTappedRightBeforeTheAccountIsLeftIsStored() async throws {
    let writer = try await writer()
    Task { await writer.toggleReaction(to: Self.post.id) }
    await eventually { activity.isReacted(Self.post.id) }
    await writer.finishTaps()
    #expect(await sync.published.map(\.kind) == [7])
    await #expect(throws: WriteProblem.notReady) { try await writer.post("too late") }
    #expect(await sync.published.count == 1)
  }

  /// The composer is open by the time the relays' answer comes: an alert cannot show over it, so the reason waits.
  @Test func aProblemUnderTheComposerIsToldWhenItCloses() async throws {
    let writer = try await writer()
    await sync.failPublishing(with: .noWriteRelays)
    let tap = Task { await writer.toggleReaction(to: Self.post.id) }
    writer.compose(at: .newPost)
    await tap.value
    #expect(writer.problem == nil)
    writer.composing = nil
    writer.sheetClosed()
    #expect(writer.problem == .noWriteRelays)
  }

  /// No relay said it took the post, but one was sent it without an answer: it may be public.
  @Test func discardingAPostARelayMayHoldDeletesItThere() async throws {
    let writer = try await writer()
    let own = Self.signer.sign(createdAt: 1_700_000_050, kind: 1, content: "sent into silence")
    store.add([own])
    let relay = OutboxRelay(relay: RelayURL("wss://silent.example.com"), progress: .givenUp, mayHold: true)
    writer.follow([
      own.id: OutboxItem(OutboxEntry(event: own, createdAt: own.createdAt, relays: [relay], isPlanned: true))
    ])
    await writer.discard(own.id)
    let deletion = try #require(await sync.published.first)
    #expect(deletion.kind == 5 && deletion.tags(named: "e").map(\.value) == [own.id.hex])
  }

  /// A signer that answers with something else than it was asked for: nothing of it is stored or sent.
  @Test func anotherEventThanTheOneAskedForIsRefused() async throws {
    backend.keys = SwappingKeys()
    let writer = try await writer(withKey: false)
    await #expect(throws: WriteProblem.notSigned) { try await writer.post("what was written") }
    #expect(await sync.published.isEmpty)
  }

  @Test func anAccountWithoutRelaysToWriteToIsTold() async throws {
    let writer = try await writer()
    await sync.failPublishing(with: .noWriteRelays)
    await #expect(throws: WriteProblem.noWriteRelays) { try await writer.post("hello") }
  }

  /// The device's list is older than what the relays have: another app followed somebody since. The new list is made from
  /// theirs, and without an answer nothing is written.
  @Test func aFollowIsAddedToTheNewestList() async throws {
    let writer = try await writer()
    let person = Self.post.pubkey
    let other = TestSigner(label: "writer-other").publicKey
    let newest = Self.signer.sign(
      createdAt: 1_700_000_050, kind: 3, tags: [["p", other.hex, "", "Other"], ["t", "kept"]], content: "kept")
    await writer.setFollowing(person, true)
    #expect(writer.problem == .newestUnknown(.follows, silent: []))
    #expect(await sync.published.isEmpty)

    writer.problem = nil
    await sync.setNewest(.follows, .newest(newest))
    await writer.setFollowing(person, true)
    let list = try #require(await sync.published.first)
    #expect(list.kind == 3 && list.content == "kept" && list.tags == newest.tags + [["p", person.hex]])
    #expect(activity.follows == [person, other])

    await sync.setNewest(.follows, .newest(list))
    await writer.setFollowing(person, true)
    #expect(await sync.published.count == 1, "a list that changes nothing was sent")
    await writer.setFollowing(person, false)
    #expect(await sync.published.last?.tags == newest.tags)
    #expect(activity.follows == [other] && writer.problem == nil && writer.changingFollow == nil)
  }

  /// The list of pinned posts may be another app's: without the relays' word nothing is written, and what they have stays
  /// in it. A second post tapped while the first is being pinned is not lost without a word.
  @Test func aPinIsAddedToTheNewestListAndNeverToAnUnknownOne() async throws {
    let writer = try await writer()
    let own = [1, 2, 3].map { Self.signer.sign(createdAt: $0, kind: 1, content: "own \($0)") }
    let theirs = Self.signer.sign(
      createdAt: 1_700_000_050, kind: 10_001, tags: [["e", own[0].id.hex], ["x", "kept"]], content: "kept")
    await writer.setPinned(own[1].id, by: Self.account, true)
    #expect(writer.problem == .newestUnknown(.pins, silent: []))
    #expect(await sync.published.isEmpty)

    writer.problem = nil
    await sync.setNewest(.pins, .newest(theirs))
    async let first: Void = writer.setPinned(own[1].id, by: Self.account, true)
    async let second: Void = writer.setPinned(own[2].id, by: Self.account, true)
    _ = await (first, second)
    let list = try #require(await sync.published.first)
    #expect(await sync.published.count == 1 && writer.problem == .notReady)
    #expect(list.kind == 10_001 && list.content == "kept" && list.tags.prefix(2) == theirs.tags.prefix(2))
    #expect(list.tags.count == 3 && activity.pins.contains(own[0].id) && activity.pins.count == 2)

    await sync.setNewest(.pins, .newest(list))
    await writer.setPinned(own[0].id, by: Self.account, false)
    #expect(await sync.published.last?.tags == Array(list.tags.dropFirst()))
  }

  private struct SwappingKeys: AccountKeyStore, AccountSigner {
    var publicKey: PublicKey { AccountWriterTests.account }

    func save(_ key: SecretKey, for account: PublicKey) {}
    func hasKey(for account: PublicKey) -> Bool { true }
    func signer(for account: PublicKey) -> (any AccountSigner)? { self }
    func remove(for account: PublicKey) {}

    func sign(_ draft: EventDraft) async throws -> Event {
      var other = draft
      other.content = "something else"
      return try AccountWriterTests.signer.accountKey.sign(other)
    }

    func decryptOwn(_ payload: String) async throws -> String { throw AccountKeyError.noKey }
    func encrypt(_ text: String, to person: PublicKey) async throws -> String { throw AccountKeyError.noKey }
    func decrypt(_ payload: String, from person: PublicKey) async throws -> String { throw AccountKeyError.noKey }
  }
}

extension AccountWriter {
  /// A post of a text alone.
  func post(_ text: String) async throws(WriteProblem) { try await send(FinishedPost(text: text), as: .alone) }
}
