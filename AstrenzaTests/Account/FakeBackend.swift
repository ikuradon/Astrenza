import AccountKeys
import DirectMessages
import Foundation
import NostrKit
import RelayCore
import RelayPool
import RemoteSigner
import Store
import StoreCore
import Sync
import SyncCore
import Synchronization

@testable import Astrenza
@testable import TimelineSources

/// Accounts in memory: the syncs it made, the settings saved, and a network path stream the test feeds.
@MainActor
final class FakeBackend: AccountBackend {
  var currentAccount: PublicKey? {
    didSet { if let currentAccount, !accounts.contains(currentAccount) { accounts.append(currentAccount) } }
  }
  var accounts: [PublicKey] = []
  let preferences: any PreferenceStore = MemoryPreferences()
  let dataUse = DataUseLog(meter: DataUseMeter(), file: nil)
  /// What iOS tells of the app; more comes with the continuation.
  let phoneReports = AsyncStream.makeStream(of: MeasuredUse.self)
  func measuredUses() -> AsyncStream<MeasuredUse> { phoneReports.stream }
  /// What `entry(for:)` says; an account without one here is listed by its key alone.
  var entries: [PublicKey: AccountListEntry] = [:]
  private(set) var removed: [PublicKey] = []
  var keys: any AccountKeyStore = InMemoryAccountKeyStore()
  let connections: any SignerConnectionStore = InMemorySignerConnectionStore()
  /// The remote signer its accounts can connect.
  let remoteSigner = FixtureSigner()
  var signerEnvironment: SignerEnvironment { remoteSigner.environment }
  var texts = MemoryComposerDrafts()
  /// Others: the app was started again.
  var draftKeepers = DraftKeepers()
  var nip05 = FakeNIP05()
  var saved: [PublicKey: SyncSettings] = [:]
  var failSaving = false
  var failMakingSync = false
  /// The next syncs send their outbox until `FakeSync.finishOutbox()`, as one whose relays do not answer.
  var holdOutboxes = false
  private(set) var syncs: [FakeSync] = []
  /// The account of each sync of `syncs`.
  private(set) var syncAccounts: [PublicKey] = []
  private(set) var discarded: [PublicKey] = []
  /// The store the Home timeline reads (`timelineStore(for:)`).
  var timelineStore: any EventStore & Sendable = InMemoryStore()
  var failTimelineStore = false
  /// Where the Home timeline keeps its reading position (`positionStore(for:)`).
  var positions: any HomePositionStore = MemoryHomePosition()
  /// "make" for each sync asked for and "discard" for each store discarded, in order.
  private(set) var events: [String] = []
  let lifecycle: any ApplicationLifecycleSource = FixtureLifecycle()
  /// Time stands still for the pulls: they end once all relays answered.
  var pullWait: @Sendable (Duration) async -> Void = {
    if $0 != PullRule.Times.least { await PullHost.sleep(.seconds(36_000)) }
  }

  /// A pull ends with the first answer.
  func waitsForNoOtherRelay() {
    pullWait = {
      if ![PullRule.Times.least, PullRule.Times.others].contains($0) { await PullHost.sleep(.seconds(36_000)) }
    }
  }
  private var pathContinuations: [AsyncStream<NetworkPathStatus>.Continuation] = []
  /// When set, each lookup takes the NIP-05 answer of the moment it began, then waits for `releaseLookup()`.
  var holdLookups = false
  private var heldLookups: [CheckedContinuation<Void, Never>] = []
  var heldLookupCount: Int { heldLookups.count }

  func entry(for account: PublicKey) async -> AccountListEntry {
    entries[account] ?? AccountListEntry(account: account)
  }

  func removeAccount(_ account: PublicKey) throws(AccountKeyError) {
    try zaps.connections.remove(for: account)
    try mediaServers.signIns.remove(for: account)
    try forgetCredentials(of: account)
    fixtureZaps.records.removeAll(of: account)
    accounts.removeAll { $0 == account }
    if currentAccount == account { currentAccount = nil }
    texts.removeAll(of: account)
    muted.removeAll(of: account)
    marks.removeAll(of: account)
    userTimelines.removeAll(of: account)
    removed.append(account)
    events.append("remove")
  }

  func reorder(_ accounts: [PublicKey]) {
    if accounts.hasTheSame(as: self.accounts) { self.accounts = accounts }
  }

  func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey {
    let answer = nip05
    if holdLookups { await withCheckedContinuation { heldLookups.append($0) } }
    return try await AccountEntry.resolve(entry, nip05: answer).0
  }

  /// Lets the oldest held lookup answer.
  func releaseLookup() {
    guard !heldLookups.isEmpty else { return }
    heldLookups.removeFirst().resume()
  }

  func drafts(for account: PublicKey) throws -> any ComposerDrafts { texts }

  let muted = MemoryDeviceMutes()
  var failMutes = false
  func mutes(for account: PublicKey) throws -> any DeviceMutes {
    if failMutes { throw CocoaError(.fileWriteOutOfSpace) }
    return muted
  }

  let userTimelines = MemoryUserTimelines()
  func timelines(for account: PublicKey) throws -> any UserTimelineStore { userTimelines }

  let pictures = FixturePictures(name: "FakeBackend-\(UUID().uuidString)")
  func pictures(for account: PublicKey) throws -> PostPictures { try pictures.pictures(of: account) }

  var linkFile: LinkMemoryFile?
  func linkFile(for account: PublicKey) -> LinkMemoryFile? { linkFile }

  /// The store and the vaults of the accounts' messages.
  var messageStore: GRDBStore?
  let vaults = InMemoryVaultStore()
  /// As a Keychain that refuses, on a locked device.
  var failMessages = false
  func messageBox(for account: PublicKey) throws -> MessageBox {
    if failMessages { throw AccountKeyError.keychain(-25308) }
    let clock = messageClock
    return MessageBox(account: account, store: try messageStore ?? GRDBStore(), vault: vaults.vault(for: account)) {
      clock.time.withLock { $0 }
    }
  }
  func vault(for account: PublicKey) throws -> MessageVault { vaults.vault(for: account) }
  func forgetMessages(of account: PublicKey) throws(AccountKeyError) {
    vaults.remove(for: account)
    if let messageStore { try? MessageBox.forget(account, in: messageStore) }
  }
  let messageClock = MessageClock()

  final class MessageClock: Sendable {
    let time = Mutex<Int64>(1_800_000_000)
  }

  var push = PushParts.none

  let marks = MemoryMentionMarks()
  func mentionMarks(for account: PublicKey) throws -> any MentionMarkStore { marks }

  /// The address servers, the wallet and the records of its accounts' zaps.
  let fixtureZaps = FixtureZaps()
  var zaps: ZapParts { fixtureZaps.parts }
  var mediaServers = MediaServerParts.unreachable
  var failZapRecords = false
  func records(for account: PublicKey) throws -> any AccountRecords {
    if failZapRecords { throw CocoaError(.fileReadUnknown) }
    return fixtureZaps.records
  }

  func settings(for account: PublicKey) -> SyncSettings { saved[account] ?? SyncSettings() }

  func save(_ settings: SyncSettings, for account: PublicKey) throws {
    if failSaving { throw CocoaError(.fileWriteUnknown) }
    saved[account] = settings
  }

  func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync {
    events.append("make")
    if failMakingSync { throw CocoaError(.fileReadUnknown) }
    let sync = FakeSync(holdsOutbox: holdOutboxes)
    syncs.append(sync)
    syncAccounts.append(account)
    return sync
  }

  func discardUnconfirmed(_ account: PublicKey) {
    events.append("discard")
    discarded.append(account)
  }

  func timelineStore(for account: PublicKey) throws -> any EventStore & Sendable {
    if failTimelineStore { throw CocoaError(.fileReadUnknown) }
    return timelineStore
  }

  func positionStore(for account: PublicKey) throws -> any HomePositionStore { positions }

  func networkPaths() -> AsyncStream<NetworkPathStatus> {
    let (stream, continuation) = AsyncStream.makeStream(of: NetworkPathStatus.self)
    pathContinuations.append(continuation)
    return stream
  }

  func send(_ path: NetworkPathStatus) {
    for continuation in pathContinuations { continuation.yield(path) }
  }

  var lastSync: FakeSync? { syncs.last }
}

extension MediaServerParts {
  /// For accounts without a preview server.
  @MainActor static var unreachable: MediaServerParts { FixtureMediaServer(.silent).parts }
}
