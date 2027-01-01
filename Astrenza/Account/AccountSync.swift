import AccountKeys
import Compose
import DirectMessages
import NostrCrypto
import NostrKit
import RelayCore
import RelayPool
import RemoteSigner
import Resolvers
import Store
import StoreCore
import Sync
import SyncCore
import TimelineSources
import UIKit

/// What the Home tab's list asks of the sync its posts come from: the account's for Home, a second one for a timeline with
/// posts of its own (`OwnTimelineSync`).
protocol TimelinePosts: AnyObject, Sendable {
  /// Pull-to-refresh: asks every relay for its newest posts. An element each time one answered, whose posts are stored
  /// by then; the stream ends once all have or were given up. They are asked to the end, whether or not it is read on.
  func pull() async -> AsyncStream<RelayAnswers>
  /// Marks the end of what is stored so far with an empty batch in the stored events, and returns the mark's number
  /// (`storedEventsCountingMarks()`).
  func markStored() async -> Int
  /// A gap row's load (UX-3): pages the range's missing pieces from `end` and returns once that fill has ended, with
  /// how it ended; as `markStored()` does, an empty batch in the stored events marks the end of what it stored before
  /// it returns (`GapFillResult.mark`).
  func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) async -> GapFillResult
  /// The next slice of time at Home's end (decision 0002, "End slices"): what the relays hold of it is stored before it
  /// returns. `below`: the lowest post shown, for the count of posts it brought; nil counts all of the slice.
  func loadOlder(through: Int64, span: Int64, tapped: Bool, below: TimelineCursor?) async -> EndSliceResult
  /// The ranges of the timeline's gap rows on screen now: the automatic backfill leaves them to the user.
  func setGapsOnScreen(_ ranges: [ClosedRange<Int64>]) async
  func states() async -> AsyncStream<SyncState>
}

/// What the account screens need from the sync shell. `Sync` is the production one; the unit tests and the UI test
/// fixture use their own.
protocol AccountSync: TimelinePosts, MessageCarrier {
  func discover() async
  /// The account screen's start: the stored discovery snapshot is the result at once and discovery runs again in the
  /// background once the home sync started; without a usable snapshot, `discover()` (decision 0002, M2b-L).
  func launch() async
  /// `discoversLater`: that discovery waits for `homeOpened()`.
  func startHome(discoversLater: Bool) async
  func homeOpened() async
  /// The home timeline's authors (the follows discovery found, and the account itself), once discovery finished.
  func homeAuthors() async -> [PublicKey]?
  /// Reads a timeline with posts of its own beside Home, in place of the one opened before, until it is closed.
  /// `shownDownTo`: how far down its list went when it was last left; nil: it is new.
  func open(_ subject: TimelineSubject, shownDownTo: Int64?) async -> any OwnTimelineSync
  /// The resolvers' kind 0 lookup (decision 0002, "Resolvers"): asks the open relays for these authors' profiles, and
  /// returns whose the store holds once it ended, and of whom a relay answered that it has none. Those are looked for on
  /// the index relays when it is their turn (`place`), and come through the store. For an opened profile only these are
  /// asked, at once.
  func lookUpProfiles(_ authors: [PublicKey], for place: IndexLookups.Place) async -> ProfileLookupResult
  /// The resolvers' by-id lookup of quoted and reposted notes (decision 0002, "Resolvers", by-id reads): asks the
  /// relays the hints and the plan name, and returns how each note ended. `tapped`: the card's load button was tapped,
  /// which allows the full plan in mobile data mode.
  func lookUpNotes(_ ids: [PostName], hints: [PostName: NoteHints], tapped: Bool) async -> NoteLookupResult
  /// A query of the query layer (decision 0002, "Query layer"): what the store writes for it and its end; with
  /// `readsLocal` false no local result.
  func query(_ spec: QuerySpec, readsLocal: Bool) async -> AsyncStream<QueryUpdate>
  /// Where the query is covered now, without what the relays in `leavingOut` lack (`Sync.queryCoverage`).
  func queryCoverage(_ spec: QuerySpec, leavingOut: Set<RelayURL>) async -> [ClosedRange<Int64>]
  /// Every batch of events the store inserts from now on (the home timeline's feed after its first page), with the
  /// marks sent before it. An empty batch marks the end of what is stored (`markStored()`, `fillGap`): it comes after those
  /// batches, before the call returns its number; the n-th one listed is mark `marksBefore + n`.
  func storedEventsCountingMarks() async -> StoredEvents
  /// The same for a timeline about these relays (`TimelineSubject.seenOn`).
  func storedEventsCountingMarks(seenOn: Set<RelayURL>) async -> StoredEvents
  /// Stores a signed event of the account, so every list shows it, and sends it until a relay took it. Wrapped messages
  /// go the same way, and one no relay took is dropped (`MessageCarrier`).
  func publish(_ event: Event) async throws
  /// An event no relay took starts over.
  func retry(_ id: EventID) async
  /// Sends a stored post, as it is, to these relays as well.
  func broadcast(_ id: EventID, to relays: [RelayURL]) async throws
  /// Asks the relay whether it has the post; nil when it may not be read.
  func check(_ id: EventID, on relay: RelayURL) async -> PostCheck?
  /// How many events match the filter, as the one of these relays says that has the most (NIP-45); nil when none says.
  func count(_ filter: Filter, on relays: [RelayURL]) async -> Int?
  /// Only sends what the account wrote, for an account that is not shown: no discovery, no home sync, nothing else read.
  /// Returns once nothing is left that it could send, or after `stop()`.
  func sendOutbox() async
  /// A relay others find the author's posts on.
  func relayHint(for author: PublicKey) async -> RelayURL?
  /// The relays the account writes to; without one `publish` takes nothing.
  func writeRelays() async -> [RelayURL]
  /// The account's newest profile, follow list or relay list, asked from its relays now, for a change to it.
  func newest(_ record: AccountRecord) async -> NewestRecord
  /// The same for one of its lists of people.
  func newest(_ list: EventCoordinate) async -> NewestRecord
  /// Asks the account's relays for all its lists of people, which the store then has. `came`: some are there, while other
  /// relays are still waited for. The relays that said nothing or were left out; nil: none could be asked.
  func refreshPeopleLists(_ came: @Sendable () async -> Void) async -> [RelayURL]?
  /// The follows of whom the account's own read relays have nothing of the last 30 days; nil when that is not known.
  func unseenFollows() async -> [PublicKey]?
  /// What is known of relays without asking them, for the advice on the account's own list.
  func relayRecord() async -> RelayRecord
  /// What signs for the account; nil when it is read-only.
  func setSigner(_ signer: (any EventSigner)?) async
  /// The user's answer to one of `SyncState.authQuestions`, and their wish to try a failed AUTH again.
  func answerAuth(_ id: AuthQuestionID, _ answer: AuthAnswer) async
  func retryAuth() async
  func stop() async
  /// The three a look for news has beside a query (`AlertLook`; `Sync+Look`): the account's own relays are known from
  /// here on; stops, with the mark after all that was stored; and what such a look stored, for the screens of this one.
  func knowOwnRelays() async
  func stopStored() async -> Int
  func tell(stored events: [Event]) async
  func setNetworkPath(_ status: NetworkPathStatus) async
  /// `picturesWait`: pictures wait for a tap there; not when the account's preview server hands them over. `settles`: the
  /// network changed, and how many relays are read follows a while later.
  func setMobileData(_ on: Bool, picturesWait: Bool, settles: Bool) async
  /// Low Power Mode came on or went off.
  func powerModeChanged() async
  /// One step of a clean-up, between two pages (`Sync.cleanUp`); nil: nothing was deleted.
  func cleanUp(_ policy: @escaping @Sendable () async -> RetentionPolicy?) async -> RetentionReport?
  /// Follows the app's lifecycle until the returned task is cancelled (subscribe first, then the snapshot).
  func follow(lifecycle source: some ApplicationLifecycleSource) async -> Task<Void, Never>
}

/// The posts of a timeline that are not Home's (docs/spec.md, "Timelines"). Its marks count in the account's stored
/// events, and its states say whom it shows: their discovery is finished once that is known, and counts their changes.
protocol OwnTimelineSync: TimelinePosts {
  /// The people it shows; `nil` until they are known, and for one that is not made of people.
  func authors() async -> [PublicKey]?
  /// Its streams and pages end.
  func close() async
}

extension TimelineSync: OwnTimelineSync {}

/// A timeline with posts of its own of a sync without relays (the fixtures): it shows what the store holds of these
/// people, and asks the account's sync for the rest.
final class BorrowedTimeline: OwnTimelineSync {
  private let sync: any AccountSync
  private let people: [PublicKey]?
  /// What its state says otherwise than the account's sync's: of the list its people are on, or of its relays.
  private let change: (@Sendable (inout SyncState) -> Void)?

  init(
    _ sync: any AccountSync, people: [PublicKey]? = nil, change: (@Sendable (inout SyncState) -> Void)? = nil
  ) {
    (self.sync, self.people, self.change) = (sync, people, change)
  }

  func authors() async -> [PublicKey]? { people }
  func close() async {}
  func pull() async -> AsyncStream<RelayAnswers> { await sync.pull() }
  func markStored() async -> Int { await sync.markStored() }
  func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) async -> GapFillResult { await sync.fillGap(range, end: end) }
  func loadOlder(through: Int64, span: Int64, tapped: Bool, below: TimelineCursor?) async -> EndSliceResult {
    await sync.loadOlder(through: through, span: span, tapped: tapped, below: below)
  }
  func states() async -> AsyncStream<SyncState> {
    let states = await sync.states()
    guard let change else { return states }
    let (stream, own) = AsyncStream.makeStream(of: SyncState.self)
    let copying = Task {
      for await var state in states {
        change(&state)
        own.yield(state)
      }
      own.finish()
    }
    own.onTermination = { _ in copying.cancel() }
    return stream
  }
}

extension Sync: AccountSync {
  func storedEventsCountingMarks() async -> StoredEvents { await storedEventsCountingMarks(seenOn: []) }

  func open(_ subject: TimelineSubject, shownDownTo: Int64?) async -> any OwnTimelineSync {
    await openTimeline(subject, shownDownTo: shownDownTo)
  }
}

extension TimelinePosts {
  /// A sync without an automatic backfill has nothing to leave alone.
  func setGapsOnScreen(_ ranges: [ClosedRange<Int64>]) async {}

  /// A sync without relays to ask: Home ends at what the store holds.
  func loadOlder(through: Int64, span: Int64, tapped: Bool, below: TimelineCursor?) async -> EndSliceResult {
    EndSliceResult(slice: (through - span)...through, outcome: .noRelay)
  }
}

extension AccountSync {
  /// A sync that looks for nothing behind Home.
  func homeOpened() async {}

  /// A sync that knows nobody else's follow list.
  func open(_ subject: TimelineSubject, shownDownTo: Int64?) async -> any OwnTimelineSync { BorrowedTimeline(self) }

  /// A sync without an outbox: the account reads only.
  func publish(_ event: Event) async throws { throw PublishError.stopped }
  func publish(wrap: Event) async throws { throw PublishError.stopped }
  func lookUpMessageRelays(of people: [PublicKey]) async -> [PublicKey: [RelayURL]] { [:] }
  func retry(_ id: EventID) async {}
  func discard(_ id: EventID) async {}
  func broadcast(_ id: EventID, to relays: [RelayURL]) async throws { throw PublishError.stopped }
  func check(_ id: EventID, on relay: RelayURL) async -> PostCheck? { nil }
  func count(_ filter: Filter, on relays: [RelayURL]) async -> Int? { nil }
  func sendOutbox() async {}
  func relayHint(for author: PublicKey) async -> RelayURL? { nil }
  func writeRelays() async -> [RelayURL] { [] }
  func storedEventsCountingMarks(seenOn: Set<RelayURL>) async -> StoredEvents { await storedEventsCountingMarks() }
  func newest(_ record: AccountRecord) async -> NewestRecord { .unknown(silent: []) }
  func newest(_ list: EventCoordinate) async -> NewestRecord { .unknown(silent: []) }
  func refreshPeopleLists(_ came: @Sendable () async -> Void) async -> [RelayURL]? { nil }
  func unseenFollows() async -> [PublicKey]? { nil }
  func relayRecord() async -> RelayRecord { RelayRecord() }
  func setSigner(_ signer: (any EventSigner)?) async {}
  func answerAuth(_ id: AuthQuestionID, _ answer: AuthAnswer) async {}
  func retryAuth() async {}
  func knowOwnRelays() async {}
  func stopStored() async -> Int {
    await stop()
    return await markStored()
  }
  func tell(stored events: [Event]) async {}
  func powerModeChanged() async {}
  func networkChanged(isMobileData on: Bool) async { await setMobileData(on, picturesWait: on, settles: true) }
  func cleanUp(_ policy: @escaping @Sendable () async -> RetentionPolicy?) async -> RetentionReport? { nil }

  /// A sync without relays to ask (the fixtures make no resolvers): every note fails.
  func lookUpNotes(_ ids: [PostName], hints: [PostName: NoteHints], tapped: Bool) async -> NoteLookupResult {
    NoteLookupResult(failed: Set(ids))
  }
}

/// Where the accounts live: the list of accounts and the current one, one store per account (its settings with it), the
/// NIP-05 lookups, the syncs, and the lifecycle and network path sources they follow. A store is opened for an account on
/// the list or one a sync was made for (the entry screen looks it up); for any other one, `AccountNotListed`.
@MainActor
protocol AccountBackend: AnyObject {
  /// The account the app opens with; nil until one was confirmed on the entry screen. Setting one puts it on the list.
  var currentAccount: PublicKey? { get set }
  /// The accounts of this device in the user's order, a new one last.
  var accounts: [PublicKey] { get }
  /// Puts them in another order. Anything but the same accounts changes nothing: none is lost or made here.
  func reorder(_ accounts: [PublicKey])
  /// Where what is chosen for the whole app is kept (`AppPreferences`).
  var preferences: any PreferenceStore { get }
  /// How much is kept, one choice for all accounts, and what the storage page counts and cleans (docs/spec.md,
  /// "Storage"). `storage(of:)` throws for an account that is not on the list.
  var storageLimits: StorageLimits { get set }
  var pictureCache: ImageCache { get }
  func storage(of account: PublicKey) throws -> AccountStorage
  /// Where what went over the network is counted and kept, for all accounts together (docs/spec.md, "Data use").
  var dataUse: DataUseLog { get }
  /// What iOS measured of the app, as it tells it (`PhoneReports`).
  func measuredUses() -> AsyncStream<MeasuredUse>
  /// What the list of accounts says of one, from what is stored.
  func entry(for account: PublicKey) async -> AccountListEntry
  /// Takes the account off this device: its wallet's connection, what signs in to its preview server and its key, then
  /// its place on the list, then its store with everything in it. Throws when the Keychain refuses one of the three: the
  /// account stays then, without those that were gone already. Its session and its outbox sender must have stopped. No
  /// account is the current one after it was removed.
  func removeAccount(_ account: PublicKey) throws(AccountKeyError)
  /// The key an entry names (an npub, an nprofile or a NIP-05 address).
  func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey
  /// The account's saved sync settings, or the defaults.
  func settings(for account: PublicKey) -> SyncSettings
  func save(_ settings: SyncSettings, for account: PublicKey) throws
  func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync
  /// The account's store, as the home timeline reads it (off the main actor, `HomeFeed`).
  func timelineStore(for account: PublicKey) throws -> any EventStore & Sendable
  /// Where the account's home reading position is kept (UX-2).
  func positionStore(for account: PublicKey) throws -> any HomePositionStore
  /// The timelines the user defined, each with its own place (docs/spec.md, "Timelines").
  func timelines(for account: PublicKey) throws -> any UserTimelineStore
  /// Deletes what a lookup of an account that was never confirmed left on the device (its sync has stopped). An
  /// account confirmed before keeps its store.
  func discardUnconfirmed(_ account: PublicKey)
  /// The private keys of the accounts that can write (decision 0006).
  var keys: any AccountKeyStore { get }
  /// The connections of those that write with a remote signer instead, and what a signer is reached with.
  var connections: any SignerConnectionStore { get }
  var signerEnvironment: SignerEnvironment { get }
  var signerApp: SignerApp { get }
  /// What zaps are made with, the connections to the accounts' wallets among it (docs/spec.md, "Zaps").
  var zaps: ZapParts { get }
  /// Where the account keeps what `ZapBook` reads, and the settings of its preview server.
  func records(for account: PublicKey) throws -> any AccountRecords
  /// What the accounts' preview servers are asked with (docs/spec.md, "Preview server").
  var mediaServers: MediaServerParts { get }
  /// What push servers are used with (docs/spec.md, "Notifications").
  var push: PushParts { get }
  /// The texts written and not posted (docs/spec.md, W7).
  func drafts(for account: PublicKey) throws -> any ComposerDrafts
  /// What reads and writes them, and keeps those a store did not take.
  var draftKeepers: DraftKeepers { get }
  /// The mutes made on this device (docs/spec.md, "Mutes").
  func mutes(for account: PublicKey) throws -> any DeviceMutes
  /// The pictures of the account's posts until they are posted, and where they go (docs/spec.md, "Pictures in a post").
  func pictures(for account: PublicKey) throws -> PostPictures
  /// What the videos of the posts are played with.
  var videos: VideoParts { get }
  /// Where what the account's lists learned of links and pictures is kept across launches; nil: nowhere.
  func linkFile(for account: PublicKey) -> LinkMemoryFile?
  /// Where the account stands with its mentions (docs/spec.md, "Mentions").
  func mentionMarks(for account: PublicKey) throws -> any MentionMarkStore
  /// The account's direct messages (docs/spec.md, "Direct messages"), a new one at each call. A Keychain that cannot be
  /// asked throws.
  func messageBox(for account: PublicKey) throws -> MessageBox
  /// Seals what was decrypted for the account. A Keychain that cannot be asked throws.
  func vault(for account: PublicKey) throws -> MessageVault
  /// Deletes what was decrypted of the account's messages, and the key it is kept under: with the account's key they can
  /// be read again. No box of the account may be open. Nothing happens when the Keychain refuses.
  func forgetMessages(of account: PublicKey) throws(AccountKeyError)
  var lifecycle: any ApplicationLifecycleSource { get }
  /// The clock of the pulls (`PullHost`).
  var pullWait: @Sendable (Duration) async -> Void { get }
  func networkPaths() -> AsyncStream<NetworkPathStatus>
  /// The resolvers of a home timeline on `sync` (decision 0002, "Resolvers"), whose pictures come by the account's
  /// `pictures`; nil: rows show stored profiles only.
  func makeResolvers(for sync: any AccountSync, pictures: PictureRoute) -> Resolvers?
}

extension [PublicKey] {
  /// The same accounts, in whatever order.
  func hasTheSame(as accounts: [PublicKey]) -> Bool { count == accounts.count && Set(self) == Set(accounts) }
}

/// The account is neither on the list nor being looked up: it was removed, and its store is not made again.
struct AccountNotListed: Error {}

/// An account of this device as the list of accounts shows it.
struct AccountListEntry: Identifiable, Hashable, Sendable {
  let account: PublicKey
  var name: String?
  var picture: String?
  /// Its key is on this device, or a remote signer signs for it.
  var canWrite = false
  var signsRemotely = false
  /// What it wrote and no relay took yet, what no relay took at all, and the texts not posted.
  var waiting = 0
  var failed = 0
  var drafts = 0
  /// Its direct messages that not everybody got yet.
  var messages = 0
  var hasWallet = false
  var hasMediaServer = false
  /// Those whose end is not known.
  var openPayments = 0
  var id: PublicKey { account }
}

/// Where a text that was not posted stays, one per place and account.
protocol ComposerDrafts: Sendable {
  func saveDraft(_ draft: ThreadDraft, at place: DraftPlace, account: PublicKey) throws
  func draft(at place: DraftPlace, account: PublicKey) throws -> ThreadDraft?
  /// All of them, the last written first.
  func drafts(account: PublicKey) throws -> [KeptDraft]
  func removeDraft(at place: DraftPlace, account: PublicKey) throws
}

extension GRDBStore: ComposerDrafts {}

extension AccountBackend {
  /// Backends without files (test fakes) keep and send no pictures.
  func pictures(for account: PublicKey) throws -> PostPictures { throw AccountNotListed() }

  /// Backends without files keep messages in memory, for the box alone.
  func messageBox(for account: PublicKey) throws -> MessageBox {
    MessageBox(account: account, store: try GRDBStore(), vault: InMemoryVaultStore().vault(for: account))
  }

  /// Nor anything else that was decrypted: nothing opens under the next one.
  func vault(for account: PublicKey) throws -> MessageVault { InMemoryVaultStore().vault(for: account) }

  func forgetMessages(of account: PublicKey) throws(AccountKeyError) {}

  /// Backends without files (the fixture account, test fakes) learn links anew at each launch.
  func linkFile(for account: PublicKey) -> LinkMemoryFile? { nil }

  /// Backends without network loads (the fixture account, test fakes) resolve nothing.
  func makeResolvers(for sync: any AccountSync, pictures: PictureRoute) -> Resolvers? { nil }

  var pullWait: @Sendable (Duration) async -> Void { PullHost.sleep }
  var signerApp: SignerApp { .system }
  var videos: VideoParts { .app }
  var push: PushParts { .none }
}

/// An app on this phone that takes `nostrconnect://` links.
struct SignerApp {
  let canOpen: @MainActor (URL) -> Bool
  let open: @MainActor (URL) -> Void

  /// Whichever one says so (`LSApplicationQueriesSchemes` in Config/Info.plist names the scheme). Asked before the button
  /// shows: trying to open the link instead, as iOS 27 suggests, would offer the button without such an app.
  @diagnose(DeprecatedDeclaration, as: ignored, reason: "canOpenURL")
  static let system = SignerApp(
    canOpen: { UIApplication.shared.canOpenURL($0) }, open: { UIApplication.shared.open($0) })
}
