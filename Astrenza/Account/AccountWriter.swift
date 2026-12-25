import Compose
import ContentParser
import Foundation
import NostrCrypto
import NostrKit
import Observation
import RelayCore
import Store
import StoreCore
import SwiftUI
import Sync
import TimelineSources

/// What the account writes (docs/spec.md, "Writing"): it builds the event, signs it with the account's key, checks what
/// came back and hands it to the sync, which shows it at once and sends it. One per account session; every list and the
/// composer share it. The key itself never comes here.
@MainActor @Observable
final class AccountWriter {
  let account: PublicKey
  /// What signs for the account; nil: it is read-only.
  var signing: Signing?
  /// Counts the times what signs came, went or could not be taken away: the messages, which need it, start over at each.
  var keyChanges = 0
  /// What the last tap on a post could not do; an alert says it once.
  var problem: WriteProblem?
  /// One that came while a sheet was open, which an alert under it cannot show over: it is told when the sheet closed.
  @ObservationIgnored private var laterProblem: WriteProblem?
  /// What the composer is open for; nil while it is closed.
  var composing: ComposerRequest?
  /// The post the user is asked about: whether to delete it, or to discard it although no relay has it.
  var deleting: EventID?
  var discarding: EventID?
  /// The post a swipe asks about: whether to repost it.
  var reposting: EventID?
  /// The person whose follow is being changed: their relays are asked for the newest list first, which takes a moment.
  private(set) var changingFollow: PublicKey?
  /// The editor of the account's profile is open.
  var isEditingProfile = false
  /// What the zap sheet is open for.
  var zapping: ZapSubject?
  /// The model of the sheet that is open, until it has closed.
  @ObservationIgnored weak var zapSheet: ZapModel?
  /// The sheet with who reacted to a post, and the one with the emoji to react with.
  var reacting: ReactionSheet? { didSet { if reacting != nil { isReactionSheetOpen = true } } }
  var choosingEmoji: EmojiRequest? { didSet { if choosingEmoji != nil { isReactionSheetOpen = true } } }
  /// Until it has closed.
  @ObservationIgnored private var isReactionSheetOpen = false
  /// The text the system's translation is open for.
  var translating: String?
  /// What the share sheet is open for.
  var sharing: SharedAddress?
  /// What the account wrote and no relay took, by id.
  private(set) var unsent: [EventID: OutboxItem] = [:]
  /// The post whose relays are shown.
  var showingRelays: PostRelaysRequest?

  /// What the account reacted to and reposted, a tap being carried out included.
  @ObservationIgnored let activity: OwnActivityModel
  /// How the account's posts and those it sent on went out.
  @ObservationIgnored let deliveries = PostDeliveries()
  /// What the account mutes. Not written anywhere but on this device, so a read-only account mutes too.
  @ObservationIgnored let mutes: MuteModel
  /// The account's remote signer, when it has one.
  @ObservationIgnored let remote: RemoteSignerModel
  /// The account's wallet, and the payments it was asked for.
  @ObservationIgnored let wallet: WalletModel
  /// The account's custom emoji.
  @ObservationIgnored private(set) lazy var emoji = AccountEmoji(writer: self)
  @ObservationIgnored let backend: any AccountBackend
  @ObservationIgnored private(set) var sync: (any AccountSync)?
  @ObservationIgnored private let now: () -> Int64
  /// The time a preview server compares a permission with.
  @ObservationIgnored var clock: () -> Int64 = { Int64(Date.now.timeIntervalSince1970) }
  /// The taps on posts being carried out: the same one meanwhile does nothing, or a quick double tap would send two.
  @ObservationIgnored private var busy: Set<PostTap> = []
  /// Lets go of what was read with the key before it is deleted (`MessagesModel.close`).
  @ObservationIgnored var keyGoes: (@MainActor () async -> Void)?
  /// What `finishTaps` waits for.
  @ObservationIgnored let taps = OpenTaps()
  /// The time of the last event written.
  @ObservationIgnored private var lastWritten: Int64 = 0
  /// The device's other accounts, for a tap from one of them; nil for such an account itself.
  @ObservationIgnored weak var others: (any OtherAccounts)?
  /// The posts of the account shown that this one was made to answer (`GuestAccount`).
  @ObservationIgnored var lent: [EventID: LentPost] = [:]
  /// The sync was given what signs for the account.
  @ObservationIgnored var syncSigns = false

  init(
    account: PublicKey, activity: OwnActivityModel, backend: any AccountBackend,
    now: @escaping () -> Int64 = { Int64(Date.now.timeIntervalSince1970) }
  ) {
    self.account = account
    self.activity = activity
    self.backend = backend
    self.now = now
    let remote = RemoteSignerModel(account: account, backend: backend)
    self.remote = remote
    wallet = WalletModel(account: account, backend: backend)
    mutes = MuteModel(
      account: account, source: AccountMutes(account: account, backend: backend, remote: remote), now: now)
    wallet.tells = { [weak self] payment, end in Task { await self?.zapEnded(payment, end) } }
    refreshKey()
  }

  // MARK: - The sync

  /// The session's sync, also after a restart made another one.
  func attach(_ sync: any AccountSync, opensWallet: Bool = true) async {
    self.sync = sync
    refreshKey()
    if opensWallet { wallet.open() }
    await handOverSigner()
  }

  /// Only a change is written: every row's action bar reads this, and the sync's state changes several times a second.
  /// A message says itself that it was not sent, in its conversation: here it would be somebody's key and no more.
  func follow(_ outbox: [EventID: OutboxItem], _ delivered: [EventID: Delivery] = [:]) {
    let shown = outbox.filter { $0.value.status == .failed && $0.value.kind != GiftWrap.kind && !$0.value.isBroadcast }
    if shown != unsent { unsent = shown }
    deliveries.follow(outbox, delivered)
  }

  // MARK: - Texts

  /// Opens the composer, or says why the account cannot write.
  func compose(at place: DraftPlace) {
    guard canWrite else {
      problem = .readOnly
      return
    }
    composing = ComposerRequest(place: place)
  }

  func post(_ text: String, pictures: [UploadedPicture] = []) async throws(WriteProblem) {
    try await taps.carryOut { () async throws(WriteProblem) in
      try await publish { createdAt throws(ComposeRefusal) in
        try .note(text, pictures: pictures, createdAt: createdAt)
      }
    }
  }

  func reply(_ text: String, pictures: [UploadedPicture] = [], to post: EventID) async throws(WriteProblem) {
    try await taps.carryOut { () async throws(WriteProblem) in
      let parent = try await stored(post)
      let hint = await relayHint(for: parent.pubkey)
      try await publish { [account] createdAt throws(ComposeRefusal) in
        try .reply(text, pictures: pictures, to: parent, seenOn: hint, by: account, createdAt: createdAt)
      }
    }
  }

  func quote(_ text: String, pictures: [UploadedPicture] = [], of post: EventID) async throws(WriteProblem) {
    try await taps.carryOut { () async throws(WriteProblem) in
      let quoted = try await stored(post)
      let hint = await relayHint(for: quoted.pubkey)
      try await publish { [account] createdAt throws(ComposeRefusal) in
        try .quote(text, pictures: pictures, of: quoted, seenOn: hint, by: account, createdAt: createdAt)
      }
    }
  }

  func draft(at place: DraftPlace) -> String {
    (try? backend.drafts(for: account).draft(at: place, account: account)) ?? ""
  }

  /// An empty text removes the draft. Private keys are left out of it: they never go into the store.
  func saveDraft(_ text: String, at place: DraftPlace) {
    try? backend.drafts(for: account).saveDraft(DraftTags.withoutPrivateKeys(text), at: place, account: account)
  }

  // MARK: - Taps on a post

  /// The heart, and an emoji under an opened post: reacts with it, or takes the account's reactions with it back and
  /// leaves those with another.
  func toggleReaction(to post: EventID, with emoji: ReactionEmoji = .heart) async {
    let mark = OwnActivity.Mark.reaction(emoji)
    await tap(post, mark, confirmed: false) { [self] () async throws(WriteProblem) in
      let isReacted = activity.emoji(on: post).contains(emoji)
      activity.expect(mark, !isReacted, on: post)
      if isReacted { return try await takeBack(activity.events(for: mark, on: post)) }
      let event = try await stored(post)
      let hint = await relayHint(for: event.pubkey)
      try await publish { createdAt throws(ComposeRefusal) in
        .reaction(to: event, with: emoji, seenOn: hint, createdAt: createdAt)
      }
    }
  }

  func repost(_ post: EventID) async {
    await tap(post, .repost) { [self] () async throws(WriteProblem) in
      guard !activity.isReposted(post) else { return }
      activity.expect(.repost, true, on: post)
      let event = try await stored(post)
      let hint = await relayHint(for: event.pubkey)
      try await publish { createdAt throws(ComposeRefusal) in
        try .repost(of: event, seenOn: hint, createdAt: createdAt)
      }
    }
  }

  func undoRepost(of post: EventID) async {
    await tap(post, .repost) { [self] () async throws(WriteProblem) in
      activity.expect(.repost, false, on: post)
      try await takeBack(activity.events(for: .repost, on: post))
    }
  }

  /// Deletes a post of the account.
  func delete(_ post: EventID) async {
    await tap(post) { [self] () async throws(WriteProblem) in try await takeBack([post]) }
  }

  /// Follows the person, or no longer, on the newest list (`newest`).
  func setFollowing(_ person: PublicKey, _ follows: Bool) async {
    guard canWrite else { return tell(.readOnly) }
    guard changingFollow == nil else {
      if changingFollow != person { tell(.notReady) }
      return
    }
    changingFollow = person
    defer { changingFollow = nil }
    await carryOut { () async throws(WriteProblem) in
      let list = try await newest(.follows)
      if let list { activity.apply([list]) }
      try await publish { createdAt in .followList(list, following: person, follows, createdAt: createdAt) }
    }
  }

  /// Try again, for something no relay took.
  func retry(_ id: EventID) async {
    await carryOut {
      await sync?.retryAuth()
      await sync?.retry(id)
    }
  }

  /// Takes back something no relay took. A post, repost or reaction that a relay may hold without having said so needs a
  /// deletion request, or it could come back. Nothing else does: deleting a list would delete all of it.
  func discard(_ id: EventID) async {
    if canWrite, let item = unsent[id], item.mayBeHeld, [1, 6, 7, 16].contains(item.kind) { return await delete(id) }
    await carryOut { await sync?.discard(id) }
  }

  /// What no relay took, the newest first.
  var notSent: [NotSent] {
    unsent.map { NotSent(id: $0.key, item: $0.value) }
      .sorted { ($0.item.createdAt, $0.id) > ($1.item.createdAt, $1.id) }
  }

  // MARK: - Signing and handing over

  /// The composer, the profile's editor, the zap sheet, the share sheet or one with reactions closed.
  func sheetClosed() {
    isReactionSheetOpen = false
    if let laterProblem { problem = laterProblem }
    laterProblem = nil
  }

  /// What was not told yet: the account was left meanwhile, and its screens are gone.
  var untold: WriteProblem? { problem ?? laterProblem }

  func tell(_ new: WriteProblem) {
    let isSheetOpen =
      composing != nil || sharing != nil || zapping != nil || zapSheet != nil || isReactionSheetOpen || isEditingProfile
      || showingRelays != nil
    if isSheetOpen { laterProblem = new } else { problem = new }
  }

  /// `mark`: what the tap gives the post or takes back. `confirmed`: the user answered a question for it, so it is never
  /// dropped without a word while an earlier one is still being carried out. A second tap on the heart is.
  private func tap(
    _ post: EventID, _ mark: OwnActivity.Mark? = nil, confirmed: Bool = true,
    _ work: () async throws(WriteProblem) -> Void
  ) async {
    guard canWrite else { return tell(.readOnly) }
    let tap = PostTap(post: post, mark: mark)
    guard busy.insert(tap).inserted else {
      if confirmed { tell(.notReady) }
      return
    }
    defer {
      busy.remove(tap)
      if let mark { activity.settle(mark, on: post) }
    }
    await carryOut(work)
  }

  private func carryOut(_ tap: () async throws(WriteProblem) -> Void) async {
    do { try await taps.carryOut(tap) } catch { tell(error) }
  }

  /// The account is left: returns once every tap being carried out, a follow being changed and a post being published
  /// are stored or were told. None begins any more. It waits for no relay but those a change of the follow list, the
  /// profile or the relay list asks for the newest one, as long as `Sync.newest` does: seconds. A remote signer has
  /// `limit` for what is left: then its connection closes, and what it has not signed ends and is told.
  func finishTaps(limit: Duration = .seconds(30)) async {
    let waiting = Task { [remote] in
      try? await Task.sleep(for: limit)
      if !Task.isCancelled { await remote.close() }
    }
    await taps.close()
    waiting.cancel()
    await remote.close()
  }

  private func takeBack(_ ids: [EventID]) async throws(WriteProblem) {
    guard !ids.isEmpty else { return }
    var events: [Event] = []
    for id in ids { events.append(try await stored(id)) }
    try await publish { [account] createdAt throws(ComposeRefusal) in
      try .deletion(of: events, by: account, createdAt: createdAt)
    }
  }

  func stored(_ id: EventID) async throws(WriteProblem) -> Event {
    if let lent = lent[id] { return lent.event }
    guard let event = await read({ try $0.event(id: id) }) else { throw .notStored }
    return event
  }

  /// Reads the account's store off the main actor; nil when it has none or cannot be read.
  func read<Value: Sendable>(
    _ body: @escaping @Sendable (any EventStore & Sendable) throws -> Value?
  ) async -> Value? {
    guard let store = try? backend.timelineStore(for: account) else { return nil }
    return await Task.detached { try? body(store) }.value
  }

  /// Signs what `compose` builds and hands it to the sync; nil: there is nothing to write.
  func publish(_ compose: (Int64) throws(ComposeRefusal) -> EventDraft?) async throws(WriteProblem) {
    guard signer != nil else { throw .readOnly }
    guard let sync else { throw .notReady }
    let built: EventDraft?
    // Later than the last one: a heart given, taken back and given again within a second would be the same event, which
    // is deleted already.
    lastWritten = max(now(), lastWritten + 1)
    do { built = try compose(lastWritten) } catch { throw .refused(error) }
    guard let draft = built else { return }
    let event = try await signed(draft)
    do {
      try await sync.publish(event)
    } catch PublishError.noWriteRelays {
      throw .noWriteRelays
    } catch PublishError.stopped {
      throw .notReady
    } catch {
      throw .notStored
    }
    // Before the store's own word of it arrives, so the button the user tapped changes at once.
    activity.apply([event])
  }
}

extension AccountWriter {
  /// The text of a post, or of the post a reaction, a repost or a deletion is about while it is stored.
  func text(about id: EventID) async -> String? {
    guard let event = try? await stored(id) else { return nil }
    guard event.kind != 1 else { return event.content }
    let named = event.tags.last { $0.name == "e" }?.value.flatMap(EventID.init(hex:))
    guard let named else { return nil }
    return (try? await stored(named))?.content
  }

  /// Opens the share sheet.
  func share(_ post: EventID, by author: PublicKey) async {
    sharing = SharedAddress(text: await address(of: post, by: author))
  }

  /// The `nostr:` address to share a post with; no key is needed for it.
  func address(of post: EventID, by author: PublicKey, kind: Int = 1) async -> String {
    let hint = await relayHint(for: author)
    return NostrURI.address(of: post, author: author, kind: kind, seenOn: hint.map { [$0] } ?? [])
  }
}

/// A tap on a post that is being carried out; without a mark: the post is being deleted.
private struct PostTap: Hashable {
  let post: EventID
  let mark: OwnActivity.Mark?
}

/// Something no relay took.
struct NotSent: Identifiable, Hashable {
  let id: EventID
  let item: OutboxItem
}

/// What the composer writes: a new post, a reply to one, or a quote of one.
struct ComposerRequest: Identifiable, Hashable {
  let place: DraftPlace
  var id: DraftPlace { place }
}

extension EnvironmentValues {
  /// The account's writer, for the action buttons and the composer; nil in lists without an account.
  @Entry var accountWriter: AccountWriter?
}
