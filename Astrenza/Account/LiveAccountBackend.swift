import AccountKeys
import AstrenzaCore
import Compose
import DirectMessages
import Foundation
import NostrKit
import Pictures
import RelayPool
import RemoteSigner
import Resolvers
import Store
import StoreCore
import Sync
import SyncCore
import TimelineSources

/// The production accounts: one GRDB store per account in Application Support (kept out of backups), the current
/// account and the list of accounts in the user defaults, the sync over URLSession, and the system lifecycle and network
/// path. Only an account on the list keeps its store: a lookup that was not confirmed deletes its own, and so does
/// removing an account. What the app left behind when it quit during either is deleted at the next launch.
@MainActor
final class LiveAccountBackend: AccountBackend {
  static let currentAccountKey = "currentAccount"
  /// The list of accounts, a new one last. Earlier versions kept the accounts ever confirmed under it.
  static let confirmedAccountsKey = "confirmedAccounts"

  private let defaults: UserDefaults
  private let directory: URL
  /// Of what the system may delete, a file for each account.
  private let caches: URL
  private let resolver = URLSessionNIP05Resolver(userAgent: RelayPoolConfiguration(seed: 0).userAgent, meter: .app)
  private var stores: [PublicKey: GRDBStore] = [:]
  /// Accounts a sync was made for before they were on the list: the entry screen looks them up.
  private var lookedUp: Set<PublicKey> = []
  private let environment: (GRDBStore) -> SyncEnvironment
  private let paths: any NetworkPathSource
  /// Everything of the app that keeps a connection follows this one, so it all closes and comes back together.
  let lifecycle: any ApplicationLifecycleSource
  let keys: any AccountKeyStore
  private let vaults: any VaultStore
  let connections: any SignerConnectionStore
  let signerEnvironment: SignerEnvironment
  let zaps: ZapParts
  let mediaServers: MediaServerParts
  let push: PushParts
  let draftKeepers = DraftKeepers()

  /// `environment`: the sockets and the clocks of the syncs.
  init(
    defaults: UserDefaults = .standard, directory: URL = LiveAccountBackend.defaultDirectory,
    caches: URL = LiveAccountBackend.defaultCaches,
    keys: any AccountKeyStore = KeychainKeyStore(),
    connections: any SignerConnectionStore = KeychainSignerConnectionStore(),
    wallets: any WalletConnectionStore = KeychainWalletConnectionStore(),
    vaults: any VaultStore = KeychainVaultStore(),
    mediaServers: MediaServerParts = .live,
    push: PushParts = .live,
    environment: @escaping (GRDBStore) -> SyncEnvironment = {
      .live(store: $0, meter: .app, ledger: .app, pages: .app)
    },
    paths: any NetworkPathSource = SystemNetworkPathSource(),
    lifecycle: any ApplicationLifecycleSource = LingeringLifecycle.system()
  ) {
    self.defaults = defaults
    self.directory = directory
    self.caches = caches
    self.keys = keys
    self.vaults = vaults
    self.connections = connections
    self.lifecycle = lifecycle
    signerEnvironment = .live(lifecycle: lifecycle, meter: .app, ledger: .app, pages: .app)
    zaps = .live(connections: wallets, environment: signerEnvironment)
    self.mediaServers = mediaServers
    self.push = push
    self.environment = environment
    self.paths = paths
    removeUnconfirmedStores()
  }

  /// The resolvers of a home timeline on `sync`: kind 0 and by-id note lookups through it, NIP-05 badges through this
  /// backend's lookups, and the app's picture cache, link page loader and resolver memory, which every home timeline
  /// shares.
  func makeResolvers(for sync: any AccountSync, pictures: PictureRoute) -> Resolvers? {
    ResolverDisplay.shared.images = .app
    return Resolvers(environment: Self.resolverEnvironment(for: sync, nip05: resolver, pictures: pictures))
  }

  /// What the resolvers of a home timeline on `sync` run their jobs with; a card's tap reaches the sync's lookup as
  /// `tapped` (R7: the full plan in mobile data mode).
  static func resolverEnvironment(
    for sync: any AccountSync, nip05: any NIP05Resolving, pictures: PictureRoute?
  ) -> Resolvers.Environment {
    Resolvers.Environment(
      lookUpProfiles: { [sync] authors in
        let result = await sync.lookUpProfiles(authors, for: .screen)
        await ResolverDisplay.shared.lookedUp(result)
        return result
      },
      lookUpNotes: { [sync] ids, hints, tapped in await sync.lookUpNotes(ids, hints: hints, tapped: tapped) },
      nip05: nip05, images: .app, previews: previews, memory: .app,
      now: { Instant(milliseconds: Int64(ProcessInfo.processInfo.systemUptime * 1000)) },
      pictures: pictures)
  }

  /// The app's link page loader: its own session with the short timeout (`LinkPreviewLoader`).
  static let previews = LinkPreviewLoader.standard(
    userAgent: RelayPoolConfiguration(seed: 0).userAgent, meter: .app, ended: LinkPreviewLoader.tellDisplay)

  var currentAccount: PublicKey? {
    get { defaults.string(forKey: Self.currentAccountKey).flatMap(PublicKey.init(hex:)) }
    set {
      let known = accounts
      keep(newValue.map { known.contains($0) ? known : known + [$0] } ?? known)
      defaults.set(newValue?.hex, forKey: Self.currentAccountKey)
    }
  }

  var preferences: any PreferenceStore { defaults }

  var storageLimits: StorageLimits {
    get { .stored(in: defaults) }
    set { newValue.store(in: defaults) }
  }

  var pictureCache: ImageCache { .app }
  var dataUse: DataUseLog { .app }
  func measuredUses() -> AsyncStream<MeasuredUse> { PhoneReports.uses() }

  func storage(of account: PublicKey) throws -> AccountStorage {
    let pictures = pictureDirectory(of: account)
    return AccountStorage(
      store: try store(for: account), files: [pictures, linkURL(of: account)], draftPictures: pictures)
  }

  var accounts: [PublicKey] {
    var accounts = (defaults.stringArray(forKey: Self.confirmedAccountsKey) ?? []).compactMap(PublicKey.init(hex:))
    if let current = currentAccount, !accounts.contains(current) { accounts.append(current) }
    return accounts
  }

  func reorder(_ accounts: [PublicKey]) {
    if accounts.hasTheSame(as: self.accounts) { keep(accounts) }
  }

  private func keep(_ accounts: [PublicKey]) {
    defaults.set(accounts.map(\.hex), forKey: Self.confirmedAccountsKey)
  }

  func entry(for account: PublicKey) async -> AccountListEntry {
    let (keys, connections, store, files) = (
      keys, connections, try? store(for: account), DraftPictureFiles(directory: pictureDirectory(of: account))
    )
    let (vaults, wallets, signIns) = (vaults, zaps.connections, mediaServers.signIns)
    return await Task.detached {
      let signing = AccountWriter.Signing(of: account, keys: keys, connections: connections)
      var entry = AccountListEntry(account: account, canWrite: signing != nil, signsRemotely: signing == .remote)
      entry.hasWallet = (try? wallets.connection(for: account)) != nil
      entry.hasMediaServer = (try? signIns.signIn(for: account)) != nil
      guard let store else { return entry }
      entry.openPayments = (try? ZapBook(records: store, account: account).payments().count) ?? 0
      let profile = try? store.events(matching: Filter(authors: [account], kinds: [0], limit: 1)).first
      let metadata = profile.flatMap(ProfileMetadata.init(event:))
      (entry.name, entry.picture) = (metadata?.shownName, metadata?.picture)
      // The outbox holds a message once for each person it is for: how many are not sent only their box can say.
      // A post that is sent on is out already.
      let written = ((try? store.outbox(account: account)) ?? [])
        .filter { $0.event.kind != GiftWrap.kind && !$0.isBroadcast }
      entry.waiting = written.count { $0.status == .waiting }
      entry.failed = written.count { $0.status == .failed }
      // A draft of pictures alone has no text in the store.
      let withoutText = files.places().count { (try? store.draft(at: $0, account: account)) == nil }
      entry.drafts = ((try? store.draftCount(account: account)) ?? 0) + withoutText
      // Without the account's key there are no messages, and asking for a vault would make it a new one.
      if entry.canWrite, let vault = try? vaults.vault(for: account),
        let unsent = try? await MessageBox(account: account, store: store, vault: vault).unsent()
      {
        entry.messages = unsent.messages
        entry.drafts += unsent.drafts
      }
      return entry
    }.value
  }

  /// The list is what decides: from the moment the account is off it, a crash leaves only files the next launch deletes.
  func removeAccount(_ account: PublicKey) throws(AccountKeyError) {
    try zaps.connections.remove(for: account)
    try mediaServers.signIns.remove(for: account)
    try forgetCredentials(of: account)
    let others = accounts.filter { $0 != account }
    if currentAccount == account { currentAccount = nil }
    keep(others)
    deleteStore(of: account)
  }

  /// Deletes the store of an account that was looked up but not confirmed. Its sync must have stopped.
  func discardUnconfirmed(_ account: PublicKey) {
    guard !accounts.contains(account) else { return }
    deleteStore(of: account)
  }

  /// The vault's key goes first: what it sealed is unreadable from then on, whatever a crash leaves of the files. One a
  /// refusing Keychain keeps opens nothing any more. The store is closed before its files go, so that whoever still
  /// holds it gets errors instead of writing into a deleted file.
  private func deleteStore(of account: PublicKey) {
    lookedUp.remove(account)
    try? vaults.remove(for: account)
    try? stores.removeValue(forKey: account)?.close()
    for suffix in ["", "-journal", "-wal", "-shm"] {
      try? FileManager.default.removeItem(
        at: directory.appending(path: "\(account.hex).sqlite\(suffix)", directoryHint: .notDirectory))
    }
    try? FileManager.default.removeItem(at: pictureDirectory(of: account))
    try? FileManager.default.removeItem(at: linkURL(of: account))
    try? FileManager.default.removeItem(at: LaunchOwnPlanet.file(of: account.hex, in: caches))
    LaunchDiary.forgetOthers(than: accounts.map(\.hex), in: defaults)
  }

  func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey {
    try await AccountEntry.resolve(entry, nip05: resolver).0
  }

  func settings(for account: PublicKey) -> SyncSettings {
    (try? store(for: account).syncSettings(account: account)) ?? SyncSettings()
  }

  func save(_ settings: SyncSettings, for account: PublicKey) throws {
    try store(for: account).save(settings, account: account)
  }

  func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync {
    if !accounts.contains(account) { lookedUp.insert(account) }
    return Sync(account: account, settings: settings, environment: environment(try store(for: account)))
  }

  func timelineStore(for account: PublicKey) throws -> any EventStore & Sendable {
    try store(for: account)
  }

  /// The account's store: its `timeline_anchor` and `read_marker` rows.
  func positionStore(for account: PublicKey) throws -> any HomePositionStore {
    StoredHomePosition(store: try store(for: account), account: account)
  }

  func timelines(for account: PublicKey) throws -> any UserTimelineStore { try store(for: account) }

  func drafts(for account: PublicKey) throws -> any ComposerDrafts { try store(for: account) }

  func mutes(for account: PublicKey) throws -> any DeviceMutes { try store(for: account) }

  func mentionMarks(for account: PublicKey) throws -> any MentionMarkStore { try store(for: account) }

  func records(for account: PublicKey) throws -> any AccountRecords { try store(for: account) }

  func messageBox(for account: PublicKey) throws -> MessageBox {
    MessageBox(account: account, store: try store(for: account), vault: try vault(for: account))
  }

  func vault(for account: PublicKey) throws -> MessageVault { try vaults.vault(for: account) }

  /// The vault's key first: what the store could not delete cannot be read any more.
  func forgetMessages(of account: PublicKey) throws(AccountKeyError) {
    try vaults.remove(for: account)
    if let store = try? store(for: account) { try? MessageBox.forget(account, in: store) }
  }

  /// Opening the store first refuses an account that was removed, and keeps the directory out of backups.
  func pictures(for account: PublicKey) throws -> PostPictures {
    let store = try store(for: account)
    let directory = pictureDirectory(of: account)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return PostPictures(files: DraftPictureFiles(directory: directory), setting: store, uploader: .app) {
      await ImageCache.app.store($0, for: $1)
    }
  }

  private func pictureDirectory(of account: PublicKey) -> URL {
    directory.appending(path: account.hex + Self.pictureSuffix, directoryHint: .isDirectory)
  }

  private static let pictureSuffix = ".pictures"

  func linkFile(for account: PublicKey) -> LinkMemoryFile? { LinkMemoryFile(url: linkURL(of: account)) }

  private func linkURL(of account: PublicKey) -> URL {
    caches.appending(path: account.hex + Self.linkSuffix, directoryHint: .notDirectory)
  }

  private static let linkSuffix = ".links.json"

  func networkPaths() -> AsyncStream<NetworkPathStatus> {
    paths.statuses()
  }

  /// The account's store, opened once per launch. Its file is made when missing, so only for an account on the list or
  /// one being looked up: a read that comes after the account was removed must not bring an empty one back.
  func store(for account: PublicKey) throws -> GRDBStore {
    if let store = stores[account] { return store }
    guard lookedUp.contains(account) || accounts.contains(account) else { throw AccountNotListed() }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var excluded = URLResourceValues()
    excluded.isExcludedFromBackup = true
    var directory = directory
    try directory.setResourceValues(excluded)
    let file = directory.appending(path: "\(account.hex).sqlite", directoryHint: .notDirectory)
    let store = try GRDBStore(path: file.path(percentEncoded: false))
    stores[account] = store
    return store
  }

  /// iOS may start the app in the background before the phone was unlocked for the first time since it started. Nothing of
  /// the app can be read then, the list of accounts neither: it looks empty, and every store like one nobody wants.
  private var canReadStores: Bool {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
    guard let store = names.first(where: { $0.hasSuffix(".sqlite") }) else { return true }
    return (try? FileHandle(forReadingFrom: directory.appending(path: store))) != nil
  }

  /// The stores, with their journals, and the pictures and links of the accounts not on the list. Only files named for a
  /// key are touched.
  private func removeUnconfirmedStores() {
    guard canReadStores else { return }
    let listed = Set(accounts.map(\.hex))
    for folder in [directory, caches] {
      let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
      for name in names {
        let hex = String(name.prefix(64))
        let suffix = name.dropFirst(64)
        let isOurs = [Self.pictureSuffix, Self.linkSuffix, LaunchOwnPlanet.suffix].contains { $0 == suffix }
        guard suffix.hasPrefix(".sqlite") || isOurs,
          let account = PublicKey(hex: hex), account.hex == hex, !listed.contains(hex)
        else { continue }
        try? FileManager.default.removeItem(at: folder.appending(path: name))
        try? vaults.remove(for: account)
      }
    }
    LaunchDiary.forgetOthers(than: Array(listed), in: defaults)
    push.records.forgetOthers(than: accounts)
  }
}

extension LiveAccountBackend {
  nonisolated static var defaultDirectory: URL {
    URL.applicationSupportDirectory.appending(path: "Accounts", directoryHint: .isDirectory)
  }

  nonisolated static var defaultCaches: URL {
    URL.cachesDirectory.appending(path: "Links", directoryHint: .isDirectory)
  }
}
