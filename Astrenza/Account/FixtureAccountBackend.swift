import TimelineSources

#if DEBUG
  import AccountKeys
  import DirectMessages
  import Foundation
  import MediaServerCore
  import NostrCrypto
  import NostrKit
  import RelayCore
  import RelayPool
  import RemoteSigner
  import Resolvers
  import SignerCore
  import Store
  import StoreCore
  import Sync
  import SyncCore

  /// Synthetic accounts for the UI tests (debug builds only): no network, and a store in memory holding a synthetic
  /// home timeline (`FixtureTimeline`). Launched with `-AstrenzaAccountFixture entry` (no account yet),
  /// `-AstrenzaAccountFixture entry-pending` (no account yet, and discovery stays on the account's lists, so the entry's
  /// loading card stays up), `entry-silent` (no relay answers the first look-up, and the second waits four seconds for a
  /// network), `-AstrenzaAccountFixture account` (one already confirmed) or
  /// `account-offline` (one confirmed, its sync paused with no network) or `account-split-refresh` (one confirmed, and
  /// a refresh stores its posts in two batches, newer first, as two relays answering apart do) or
  /// `account-late-refresh` (one confirmed, and a refresh ends with nothing stored, its posts coming from the live
  /// stream 100 ms later) or `account-quick-refresh` (the same, with a 0.3 s refresh, so that they come
  /// before the pull ends) or `account-live` (the same, its posts coming 3 s after the refresh) or
  /// `account-nothing-new` (the same, an hour after it). A launch runs discovery first in these modes; in
  /// `account-snapshot` it starts from a stored discovery result whose background discovery never ends, in
  /// `account-no-snapshot` it has none and its discovery never ends (the loading card stays), and in `account-swap` the
  /// background discovery ends `FixtureTimeline.swapSeconds` after the home sync started with one more follow, whose
  /// stored posts are newer than every other (`FixtureTimeline.swapped`). In `account-slow` Home begins only after
  /// `FixtureTimeline.slowSeconds`, long after the cover of a launch went.
  /// In `account-writer` the account's key is on the device, and one of the posts is its own: what it writes is stored
  /// and shown, and goes nowhere. In `account-writer-refused` no relay takes anything of it, that post included, until it
  /// is tried again, and then it waits. In `account-writer-question` two relays also ask who is reading.
  /// In `account-writer-messages` it has direct messages too (`FixtureMessages`). In `account-signer-messages` its key is
  /// with a signer on this iPhone instead, which says no to the first three questions about a message.
  /// A remote signer (`FixtureSigner`) that holds the same key takes the app's code in every mode, as an app on this phone
  /// would. It signs a post after three seconds, and wants a page opened before it signs a reaction.
  /// In `account-two` the account that writes is on the device beside the one shown, in `account-alerts` too, where a look
  /// for news brings something (`looksWhenLeft`).
  /// In `account-reactions` and `account-writer-reactions` people reacted to a post (`FixtureReactions`).
  /// In `account-writer-rows` another one that signs is beside it, and the newest posts are of every sort
  /// (`FixtureTimeline.rows`).
  /// In `account-writer-composer` the composer has people, hashtags and emoji to suggest (`FixtureTimeline.composing`), and
  /// in `account-writer-full` there is no room on the device for a draft; that has the other one that signs too.
  /// In `account-writer-relays` it has a long relay list with something to say about it (`FixtureTimeline.longRelayList`).
  /// In `account-writer-people` somebody it follows says much of themselves, and it has bookmarks (`FixturePeople.swift`).
  /// In `account-writer-renamed` the relays have a list of people under a newer name, and are slow to say so.
  /// In `account-strange` somebody it follows signed every number and text that could break a screen
  /// (`FixtureTimeline.strange`), and in `account-kinds` it quotes and answers what is no note
  /// (`FixtureTimeline.otherKinds`), in `account-articles` articles (`FixtureTimeline.articles`),
  /// in `account-quotes` quotes at every place of a text.
  /// In `account-pictures` its newest posts have pictures that never load, in `account-pictures-mobile` on mobile data.
  /// `FixtureMediaMode` lists the ones with a preview server, or with sites that answer; in the others there is none to
  /// reach.
  /// In `account-videos` they have videos (`FixtureVideos`), in `account-videos-mobile` on mobile data and with the
  /// picture beside one not loaded.
  /// In `account-viewer` they are for the full-screen viewer (`FixtureTimeline.viewed`), in `account-banners` and
  /// `account-banners-mobile` by people with banners (`FixtureTimeline.bannered`), in `account-newer-profiles` by people
  /// whose newest profile only a slow relay has (`FixtureTimeline.olderProfiles`).
  /// The first of its relays searches; in `account-no-search` none does.
  /// The reading position is kept in memory, or with `-AstrenzaFixturePositions fresh` (a new file) or `kept` (the file
  /// of the launch before) in the account store's tables in a file, as the app keeps it: a relaunch restores it.
  /// Zaps go to servers and a wallet in memory (`FixtureZaps`), and the pages for storage and data use have numbers of
  /// their own (`FixtureStorage`, `FixtureDataUse`).
  /// Its pictures go to a server in memory; `FixturePictures` says how one gets into the composer.
  /// The NIP-05 address `reader@example.com` names the fixture account; any other address is unknown.
  @MainActor
  final class FixtureAccountBackend: AccountBackend {
    static let launchArgument = "-AstrenzaAccountFixture"
    static let positionsArgument = "-AstrenzaFixturePositions"
    nonisolated static let address = "reader@example.com"

    var currentAccount: PublicKey? {
      didSet { if let currentAccount, !accounts.contains(currentAccount) { accounts.append(currentAccount) } }
    }
    private(set) var accounts: [PublicKey] = []
    /// With what the launch arguments say was chosen before, such as `-appearance dark` (`AppPreferences.Name`).
    let preferences: any PreferenceStore = MemoryPreferences(
      UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain))
    let keys: any AccountKeyStore = InMemoryAccountKeyStore()
    let connections: any SignerConnectionStore = InMemorySignerConnectionStore()
    private let signer = FixtureSigner()
    var signerEnvironment: SignerEnvironment { signer.environment }
    var signerApp: SignerApp { SignerApp(canOpen: { _ in true }, open: { [signer] in signer.scan($0) }) }
    private let texts = MemoryComposerDrafts()
    let draftKeepers = DraftKeepers()
    private let muted = MemoryDeviceMutes()
    private let userTimelines = MemoryUserTimelines()
    private let marks = MemoryMentionMarks()
    private let fixtureZaps = FixtureZaps()
    var zaps: ZapParts { fixtureZaps.parts }
    private let pictures = FixturePictures()
    private var media: FixtureMediaMode?
    private let noServer = FixtureMediaServer(.silent).parts
    var mediaServers: MediaServerParts { media?.server.parts ?? noServer }
    let videos = FixtureVideos.parts
    let storageFixture = FixtureStorage()
    let dataUse = FixtureDataUse.log()
    private let messages: FixtureMessages?
    private var saved: [PublicKey: SyncSettings] = [:]
    let lifecycle: any ApplicationLifecycleSource = FixtureLifecycle()
    private let discovery: FixtureDiscovery
    private let offline: Bool
    private let splitRefresh: Bool
    private let lateRefresh: FixtureTimeline.LateRefresh?
    private let launch: FixtureLaunch
    private let refuses: Bool
    private let asksWhoReads: Bool
    private let searches: Bool
    private var isOnMobileData = false
    private var stores: [PublicKey: FixtureEventStore] = [:]
    private var positions: [PublicKey: MemoryHomePosition] = [:]
    /// The file positions are kept in across launches (`-AstrenzaFixturePositions`), and its store once opened.
    private let positionFile: URL?
    private var positionDatabase: GRDBStore?

    init(
      confirmed: Bool, writes: Bool = false, refuses: Bool = false, discovery: FixtureDiscovery = .finds,
      offline: Bool = false, splitRefresh: Bool = false, lateRefresh: FixtureTimeline.LateRefresh? = nil,
      launch: FixtureLaunch = .discover, asksWhoReads: Bool = false, searches: Bool = true,
      messages: FixtureMessages? = nil, positionFile: URL? = nil
    ) {
      // Whoever has messages has the key for them, here or with the signer.
      let isWriter = writes || messages != nil
      let account = confirmed ? (isWriter ? FixtureData.writerKey.publicKey : FixtureData.account) : nil
      currentAccount = account
      if let account { accounts = [account] }
      if writes {
        try? keys.save(FixtureData.writerKey, for: FixtureData.writerKey.publicKey)
      } else if isWriter {
        let connection = SignerConnection(
          clientKey: .oneTime(), signer: FixtureSigner.own.publicKey, relays: [RelayURL("wss://127.0.0.1:4848")])
        try? connections.save(connection, for: FixtureData.writerKey.publicKey)
        signer.refuses(reads: 3)
      }
      self.refuses = refuses
      self.discovery = discovery
      self.offline = offline
      self.splitRefresh = splitRefresh
      self.lateRefresh = lateRefresh
      self.launch = launch
      self.asksWhoReads = asksWhoReads
      self.messages = messages
      self.searches = searches
      self.positionFile = positionFile
      signer.answers { kind in
        switch kind {
        case 1: .signs(after: .seconds(3))
        case 7: .wantsPage("https://signer.example.com/allow")
        default: .signs(after: .zero)
        }
      }
      // The wallet needs a moment to pay, and does not say what became of 500 sats.
      fixtureZaps.wallet.ends(after: .seconds(2)) { $0 == 500 ? .unknown(.silent) : .paid }
      // Long enough to open the mutes meanwhile. What the account wrote to others would take as long, each time.
      if messages == nil { signer.reads(.signs(after: .seconds(25))) }
    }

    static func fromLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> FixtureAccountBackend?
    {
      guard let index = arguments.firstIndex(of: launchArgument), arguments.indices.contains(index + 1) else {
        return nil
      }
      let mode = arguments[index + 1]
      let backend = FixtureAccountBackend(
        confirmed: mode.hasPrefix("account"), writes: mode.hasPrefix("account-writer"),
        refuses: mode == "account-writer-refused", discovery: FixtureDiscovery(mode: mode),
        offline: mode == "account-offline", splitRefresh: mode == "account-split-refresh",
        lateRefresh: FixtureTimeline.lateRefreshes[mode],
        launch: FixtureLaunch(mode: mode), asksWhoReads: mode == "account-writer-question",
        searches: mode != "account-no-search",
        messages: ["account-writer-messages", "account-signer-messages"].contains(mode) ? FixtureMessages() : nil,
        positionFile: positionFile(arguments))
      if ["account-two", "account-alerts"].contains(mode) {
        try? backend.keys.save(FixtureData.writerKey, for: FixtureData.writerKey.publicKey)
        backend.accounts.append(FixtureData.writerKey.publicKey)
      }
      if ["account-writer-rows", "account-writer-full"].contains(mode) {
        let second = FixtureSigner.own.publicKey
        try? backend.keys.save(FixtureSigner.own, for: second)
        backend.accounts.append(second)
        backend.store(for: second).add(FixtureTimeline.secondWriter)
      }
      backend.texts.setRoom(mode == "account-writer-full" ? 0 : .max)
      if mode == "account-writer-composer" {
        let writer = FixtureData.writerKey.publicKey
        backend.store(for: writer).add(FixtureTimeline.composing + FixtureTimeline.emoji(of: writer))
        FixtureTimeline.keepEmojiPictures()
      }
      if mode.hasPrefix("account-pictures") {
        backend.store(for: FixtureData.account).add(FixtureTimeline.waitingPictures)
        backend.isOnMobileData = mode == "account-pictures-mobile"
        FixturePictures.awaitsPictures()
      }
      if mode.hasSuffix("-reactions"), let account = backend.currentAccount {
        backend.store(for: account).add(FixtureTimeline.everyReaction(of: account))
        FixtureTimeline.keepEmojiPictures()
        FixturePictures.keepPicture(1, for: FixtureTimeline.photograph)
      }
      if mode == "account-writer-renamed" {
        let writer = FixtureData.writerKey.publicKey
        backend.store(for: writer).keepBack(FixtureTimeline.renamedList(of: writer))
      }
      backend.addsUnusualPosts(mode)
      if let media = FixtureMediaMode(mode) { backend.uses(media) }
      backend.showsPictures(mode)
      return backend
    }

    private func addsUnusualPosts(_ mode: String) {
      guard let account = currentAccount else { return }
      if mode == "account-alerts" {
        for account in accounts { store(for: account).add([FixtureTimeline.relayList(of: account)].compactMap(\.self)) }
      }
      if mode == "account-writer-relays" { store(for: account).add([FixtureTimeline.longRelayList].compactMap(\.self)) }
      if mode == "account-writer-people" { store(for: account).add(FixtureTimeline.people + FixtureTimeline.collected) }
      if mode == "account-strange" { store(for: account).add(FixtureTimeline.strange(for: account)) }
      if mode == "account-kinds" {
        store(for: account).add(FixtureTimeline.otherKinds)
        FixtureTimeline.keepHarbourPictures()
      }
      if mode.hasSuffix("-articles") || mode == "account-quotes" {
        store(for: account).add(mode == "account-quotes" ? FixtureTimeline.quotesInText : FixtureTimeline.articles)
        FixtureTimeline.keepHarbourPictures()
      }
    }

    func entry(for account: PublicKey) async -> AccountListEntry {
      let profile = try? store(for: account).events(matching: Filter(authors: [account], kinds: [0], limit: 1)).first
      let metadata = profile.flatMap(ProfileMetadata.init(event:))
      let signing = AccountWriter.Signing(of: account, keys: keys, connections: connections)
      return AccountListEntry(
        account: account, name: metadata?.shownName, picture: metadata?.picture, canWrite: signing != nil,
        signsRemotely: signing == .remote, drafts: texts.count(of: account),
        hasWallet: (try? zaps.connections.connection(for: account)) != nil,
        hasMediaServer: (try? mediaServers.signIns.signIn(for: account)) != nil,
        openPayments: (try? ZapBook(records: fixtureZaps.records, account: account).payments().count) ?? 0)
    }

    func removeAccount(_ account: PublicKey) throws(AccountKeyError) {
      try zaps.connections.remove(for: account)
      try mediaServers.signIns.remove(for: account)
      try forgetCredentials(of: account)
      fixtureZaps.records.removeAll(of: account)
      accounts.removeAll { $0 == account }
      if currentAccount == account { currentAccount = nil }
      stores[account] = nil
      positions[account] = nil
      saved[account] = nil
      texts.removeAll(of: account)
      muted.removeAll(of: account)
      userTimelines.removeAll(of: account)
      marks.removeAll(of: account)
      pictures.removeAll(of: account)
    }

    func reorder(_ accounts: [PublicKey]) {
      if accounts.hasTheSame(as: self.accounts) { self.accounts = accounts }
    }

    func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey {
      try await AccountEntry.resolve(entry, nip05: FixtureNIP05()).0
    }

    func settings(for account: PublicKey) -> SyncSettings { saved[account] ?? SyncSettings() }

    func save(_ settings: SyncSettings, for account: PublicKey) throws { saved[account] = settings }

    func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync {
      FixtureSync(
        account: account, store: store(for: account), discovery: discovery, offline: offline,
        splitRefresh: splitRefresh, lateRefresh: lateRefresh, launch: launch, refuses: refuses,
        asksWhoReads: asksWhoReads, searches: searches, messages: messages,
        readsOwnRelays: settings.mode == .ownRelays, storage: storageFixture)
    }

    func timelineStore(for account: PublicKey) throws -> any EventStore & Sendable { store(for: account) }

    /// In memory (a relaunch of the UI test app starts without a saved position), or in the positions file.
    func positionStore(for account: PublicKey) throws -> any HomePositionStore {
      if let database = try positionsInFile() { return StoredHomePosition(store: database, account: account) }
      if let position = positions[account] { return position }
      let position = MemoryHomePosition()
      positions[account] = position
      return position
    }

    private func positionsInFile() throws -> GRDBStore? {
      guard positionDatabase == nil, let positionFile else { return positionDatabase }
      positionDatabase = try GRDBStore(path: positionFile.path(percentEncoded: false))
      return positionDatabase
    }

    /// Kept where the positions are.
    func timelines(for account: PublicKey) throws -> any UserTimelineStore { try positionsInFile() ?? userTimelines }

    private func store(for account: PublicKey) -> FixtureEventStore {
      if let store = stores[account] { return store }
      let store = FixtureEventStore(FixtureTimeline.stored + (launch == .swap ? FixtureTimeline.swapped : []))
      if account == FixtureData.writerKey.publicKey { store.add(FixtureTimeline.written + FixtureTimeline.muteList) }
      if let messages { store.add(messages.records()) }
      store.add(FixtureTimeline.lists(of: account))
      let now = Int64(Date.now.timeIntervalSince1970)
      store.add(FixtureTimeline.mentions(of: account, now: now) + FixtureTimeline.zaps)
      marks.saveMentionMarks(FixtureTimeline.mentionMarks(now: now), of: account)
      stores[account] = store
      return store
    }

    func drafts(for account: PublicKey) throws -> any ComposerDrafts { texts }
    func mutes(for account: PublicKey) throws -> any DeviceMutes { muted }
    func mentionMarks(for account: PublicKey) throws -> any MentionMarkStore { marks }
    func records(for account: PublicKey) throws -> any AccountRecords { fixtureZaps.records }
    func messageBox(for account: PublicKey) throws -> MessageBox {
      MessageBox(
        account: account, store: try messages?.store ?? GRDBStore(),
        vault: (messages?.vaults ?? InMemoryVaultStore()).vault(for: account))
    }
    func forgetMessages(of account: PublicKey) throws(AccountKeyError) {
      messages?.vaults.remove(for: account)
      if let store = messages?.store { try? MessageBox.forget(account, in: store) }
    }
    func pictures(for account: PublicKey) throws -> PostPictures { try pictures.pictures(of: account) }

    /// Only a preview server's accounts load anything.
    func makeResolvers(for sync: any AccountSync, pictures: PictureRoute) -> Resolvers? {
      media?.server.resolvers(for: sync, by: pictures)
    }

    func discardUnconfirmed(_ account: PublicKey) {}

    /// What a list says after a pull stays eight times as long: a UI test looks for it only seconds after its pull. A
    /// profile's header is held back for as long as anywhere, and a pull goes on for no longer than it does at least.
    let pullWait: @Sendable (Duration) async -> Void = {
      let asEverywhere = [ProfileTimelineModel.Times.header, PullRule.Times.least]
      await PullHost.sleep(asEverywhere.contains($0) ? $0 : $0 * 8)
    }

    func networkPaths() -> AsyncStream<NetworkPathStatus> {
      let path = NetworkPathStatus(
        available: true, interfaces: [isOnMobileData ? "cellular" : "wifi"], isExpensive: isOnMobileData)
      return AsyncStream { $0.yield(path) }
    }
  }

  extension FixtureAccountBackend {
    /// The modes whose posts and profiles have pictures and videos that are there.
    private func showsPictures(_ mode: String) {
      if mode.hasPrefix("account-videos") {
        store(for: FixtureData.account).add(FixtureTimeline.videos)
        isOnMobileData = mode == "account-videos-mobile"
        if !isOnMobileData { FixturePictures.keepPicture(1, for: FixtureTimeline.photo) }
      }
      if mode == "account-viewer" {
        store(for: FixtureData.account).add(FixtureTimeline.viewed)
        FixtureTimeline.keepViewedPictures()
      }
      if mode.hasPrefix("account-banners") {
        store(for: FixtureData.account).add(FixtureTimeline.bannered)
        isOnMobileData = mode == "account-banners-mobile"
        FixturePictures.awaitsPictures()
        if !isOnMobileData { FixtureTimeline.keepBanners() }
      }
      if mode == "account-newer-profiles" {
        store(for: FixtureData.account).add(FixtureTimeline.olderProfiles)
        FixtureTimeline.keepOldAndNewPictures()
      }
    }

    private func uses(_ media: FixtureMediaMode) {
      guard let account = currentAccount else { return }
      self.media = media
      isOnMobileData = media.isOnMobileData
      store(for: account).add(media.posts)
      guard media.isConnected else { return }
      var settings = MediaServerSettings()
      settings.server = FixtureMediaServer.address
      try? save(settings, for: account)
    }

    /// The positions file `-AstrenzaFixturePositions` names: `fresh` removes the one of the launch before.
    private static func positionFile(_ arguments: [String]) -> URL? {
      guard let index = arguments.firstIndex(of: positionsArgument), arguments.indices.contains(index + 1),
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      else { return nil }
      let file = caches.appending(path: "fixture-positions.sqlite", directoryHint: .notDirectory)
      if arguments[index + 1] == "fresh" {
        for suffix in ["", "-wal", "-shm"] {
          try? FileManager.default.removeItem(at: URL(filePath: file.path(percentEncoded: false) + suffix))
        }
      }
      return file
    }
  }
#endif
