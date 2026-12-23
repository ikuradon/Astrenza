import TimelineSources

#if DEBUG
  import AccountKeys
  import Foundation
  import NostrCrypto
  import NostrKit
  import RelayCore
  import RelayPool
  import Store
  import StoreCore
  import Sync
  import SyncCore

  /// Synthetic accounts for the UI tests (debug builds only): no network, and a store in memory holding a synthetic
  /// home timeline (`FixtureTimeline`). Launched with `-AstrenzaAccountFixture entry` (no account yet),
  /// `-AstrenzaAccountFixture entry-pending` (no account yet, and discovery stays on the account's lists, so the entry's
  /// loading card stays up), `-AstrenzaAccountFixture account` (one already confirmed) or
  /// `account-offline` (one confirmed, its sync paused with no network) or `account-split-refresh` (one confirmed, and
  /// a refresh stores its posts in two batches, newer first, as two relays answering apart do) or
  /// `account-late-refresh` (one confirmed, and a refresh ends with nothing stored, its posts coming from the live
  /// stream 100 ms later) or `account-bounce-refresh` (the same, with a 0.3 s refresh, which ends during the pull's
  /// bounce) or `account-live` (the same, its posts coming 3 s after the refresh) or `account-early-refresh` (as
  /// `account-late-refresh`, and two posts stored 0.45 s in). A launch runs discovery first in these modes; in `account-snapshot` it starts from a stored discovery result whose background
  /// discovery never ends, in `account-no-snapshot` it has none and its discovery never ends (the loading card stays),
  /// and in `account-swap` the background discovery ends `FixtureTimeline.swapSeconds` after the home sync started with
  /// one more follow, whose stored posts are newer than every other (`FixtureTimeline.swapped`).
  /// In `account-writer` the account's key is on the device, and one of the posts is its own: what it writes is stored
  /// and shown, and goes nowhere. In `account-writer-refused` no relay takes anything of it, that post included, until it
  /// is tried again, and then it waits. In `account-writer-question` two relays also ask who is reading.
  /// The reading position is kept in memory, or with `-AstrenzaFixturePositions fresh` (a new file) or `kept` (the file
  /// of the launch before) in the account store's tables in a file, as the app keeps it: a relaunch restores it.
  /// The NIP-05 address `reader@example.com` names the fixture account; any other address is unknown.
  @MainActor
  final class FixtureAccountBackend: AccountBackend {
    static let launchArgument = "-AstrenzaAccountFixture"
    static let positionsArgument = "-AstrenzaFixturePositions"
    nonisolated static let address = "reader@example.com"

    var currentAccount: PublicKey?
    let keys: any AccountKeyStore = InMemoryAccountKeyStore()
    private let texts = MemoryComposerDrafts()
    private let muted = MemoryDeviceMutes()
    private var saved: [PublicKey: SyncSettings] = [:]
    let lifecycle: any ApplicationLifecycleSource = FixtureLifecycle()
    private let holdsDiscovery: Bool
    private let offline: Bool
    private let splitRefresh: Bool
    private let lateRefresh: FixtureTimeline.LateRefresh?
    private let launch: FixtureLaunch
    private let refuses: Bool
    private let asksWhoReads: Bool
    private var stores: [PublicKey: FixtureEventStore] = [:]
    private var positions: [PublicKey: MemoryHomePosition] = [:]
    /// The file positions are kept in across launches (`-AstrenzaFixturePositions`), and its store once opened.
    private let positionFile: URL?
    private var positionDatabase: GRDBStore?

    init(
      confirmed: Bool, writes: Bool = false, refuses: Bool = false, holdsDiscovery: Bool = false, offline: Bool = false,
      splitRefresh: Bool = false, lateRefresh: FixtureTimeline.LateRefresh? = nil, launch: FixtureLaunch = .discover,
      asksWhoReads: Bool = false, positionFile: URL? = nil
    ) {
      currentAccount = confirmed ? (writes ? FixtureData.writerKey.publicKey : FixtureData.account) : nil
      if writes { try? keys.save(FixtureData.writerKey, for: FixtureData.writerKey.publicKey) }
      self.refuses = refuses
      self.holdsDiscovery = holdsDiscovery
      self.offline = offline
      self.splitRefresh = splitRefresh
      self.lateRefresh = lateRefresh
      self.launch = launch
      self.asksWhoReads = asksWhoReads
      self.positionFile = positionFile
    }

    static func fromLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> FixtureAccountBackend?
    {
      guard let index = arguments.firstIndex(of: launchArgument), arguments.indices.contains(index + 1) else {
        return nil
      }
      let mode = arguments[index + 1]
      return FixtureAccountBackend(
        confirmed: mode.hasPrefix("account"), writes: mode.hasPrefix("account-writer"),
        refuses: mode == "account-writer-refused", holdsDiscovery: mode == "entry-pending",
        offline: mode == "account-offline", splitRefresh: mode == "account-split-refresh",
        lateRefresh: FixtureTimeline.lateRefreshes[mode],
        launch: FixtureLaunch(mode: mode), asksWhoReads: mode == "account-writer-question",
        positionFile: positionFile(arguments))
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

    func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey {
      try await AccountEntry.resolve(entry, nip05: FixtureNIP05()).0
    }

    func settings(for account: PublicKey) -> SyncSettings { saved[account] ?? SyncSettings() }

    func save(_ settings: SyncSettings, for account: PublicKey) throws { saved[account] = settings }

    func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync {
      FixtureSync(
        account: account, store: store(for: account), holdsDiscovery: holdsDiscovery, offline: offline,
        splitRefresh: splitRefresh, lateRefresh: lateRefresh, launch: launch, refuses: refuses,
        asksWhoReads: asksWhoReads)
    }

    func timelineStore(for account: PublicKey) throws -> any EventStore & Sendable { store(for: account) }

    /// In memory (a relaunch of the UI test app starts without a saved position), or in the positions file.
    func positionStore(for account: PublicKey) throws -> any HomePositionStore {
      if let positionFile {
        let database = try positionDatabase ?? GRDBStore(path: positionFile.path(percentEncoded: false))
        positionDatabase = database
        return StoredHomePosition(store: database, account: account)
      }
      if let position = positions[account] { return position }
      let position = MemoryHomePosition()
      positions[account] = position
      return position
    }

    private func store(for account: PublicKey) -> FixtureEventStore {
      if let store = stores[account] { return store }
      let store = FixtureEventStore(FixtureTimeline.stored + (launch == .swap ? FixtureTimeline.swapped : []))
      if account == FixtureData.writerKey.publicKey { store.add(FixtureTimeline.written + FixtureTimeline.muteList) }
      stores[account] = store
      return store
    }

    func drafts(for account: PublicKey) throws -> any ComposerDrafts { texts }
    func mutes(for account: PublicKey) throws -> any DeviceMutes { muted }

    func discardUnconfirmed(_ account: PublicKey) {}

    func networkPaths() -> AsyncStream<NetworkPathStatus> {
      AsyncStream { $0.yield(NetworkPathStatus(available: true, interfaces: ["wifi"])) }
    }
  }

  /// A sync that answers at once with the synthetic states of `FixtureData`, or whose discovery stays on the account's
  /// lists. A refresh takes five seconds, then stores the next synthetic posts (`FixtureTimeline.refreshed`) in one
  /// batch, or in two a second apart, newer first (`splitRefresh`), and marks their end as the sync does (an empty
  /// batch). With `lateRefresh` it takes that long, marks its end first with nothing stored, and stores its posts its
  /// `delay` later, as the live stream brings a post after a refresh found nothing (its first run storing its early posts
  /// before it waits).
  actor FixtureSync: AccountSync {
    private let account: PublicKey
    private let store: FixtureEventStore
    private let holdsDiscovery: Bool
    private let offline: Bool
    private let splitRefresh: Bool
    private let lateRefresh: FixtureTimeline.LateRefresh?
    private let launchMode: FixtureLaunch
    private let refuses: Bool
    private let asksWhoReads: Bool
    private var follows = FixtureData.follows
    private var swap: Task<Void, Never>?
    private var state = SyncState()
    private var subscribers: [AsyncStream<SyncState>.Continuation] = []
    private var storedSubscribers: [AsyncStream<[Event]>.Continuation] = []
    private var refreshes = 0
    /// Refresh marks sent: the number of the last one.
    private var marks = 0

    init(
      account: PublicKey, store: FixtureEventStore, holdsDiscovery: Bool = false, offline: Bool = false,
      splitRefresh: Bool = false, lateRefresh: FixtureTimeline.LateRefresh? = nil, launch: FixtureLaunch = .discover,
      refuses: Bool = false, asksWhoReads: Bool = false
    ) {
      self.account = account
      self.store = store
      self.holdsDiscovery = holdsDiscovery
      self.offline = offline
      self.splitRefresh = splitRefresh
      self.lateRefresh = lateRefresh
      launchMode = launch
      self.refuses = refuses
      self.asksWhoReads = asksWhoReads
    }

    func launch() {
      switch launchMode {
      case .discover:
        discover()
        return
      case .noSnapshot:
        state.discovery.phase = .running(.account)
      case .snapshot, .swap:
        state.discovery.phase = .finished
        state.discovery.source = .snapshot
        state.discovery.account = FixtureData.summary(account)
        state.discovery.background = .account
      }
      publish()
    }

    func discover() {
      if holdsDiscovery {
        state.discovery.phase = .running(.account)
      } else {
        state.discovery.phase = .finished
        state.discovery.account = FixtureData.summary(account)
      }
      publish()
    }

    func startHome() {
      FixtureData.home(&state, now: Date())
      state.homeFloor = FixtureTimeline.start
      state.meteredPath = false
      if offline { state.paused = .networkPathDown }
      if refuses { for post in FixtureTimeline.written { list(post, .refused) } }
      if asksWhoReads {
        state.authQuestions = FixtureData.relays.prefix(2).enumerated().map { number, relay in
          AuthQuestion(id: AuthQuestionID(value: UInt64(number)), relay: relay, account: account)
        }
      }
      publish()
      if launchMode == .swap, swap == nil {
        swap = Task {
          try? await Task.sleep(for: .seconds(FixtureTimeline.swapSeconds))
          guard !Task.isCancelled else { return }
          self.swapIn()
        }
      }
    }

    /// The background discovery's result, with one more follow: the sync moves to it and the timeline is rebuilt.
    private func swapIn() {
      follows.append(FixtureTimeline.swapAuthor)
      state.discovery.source = .discovery
      state.discovery.background = nil
      state.discovery.changes += 1
      state.discovery.followsChanges += 1
      publish()
    }

    func refresh() async -> Int {
      if let lateRefresh, !lateRefresh.early.isEmpty, refreshes == 0 {
        try? await Task.sleep(for: FixtureTimeline.earlyRefreshDelay)
        stored(lateRefresh.early)
      }
      try? await Task.sleep(for: lateRefresh?.length ?? FixtureTimeline.refreshLength)
      refreshes += 1
      let posts = FixtureTimeline.refreshed(refreshes)
      if let lateRefresh {
        let number = mark()
        Task {
          try? await Task.sleep(for: lateRefresh.delay)
          self.stored(posts)
        }
        return number
      }
      if splitRefresh {
        for (index, post) in posts.sorted(by: { $0.createdAt > $1.createdAt }).enumerated() {
          if index > 0 { try? await Task.sleep(for: .seconds(1)) }
          stored([post])
        }
      } else {
        stored(posts)
      }
      return mark()
    }

    /// An empty batch to every subscriber; returns its number.
    private func mark() -> Int {
      marks += 1
      for subscriber in storedSubscribers { subscriber.yield([]) }
      return marks
    }

    /// The fixture has no relays to fill a gap from: the fill ends at once, with nothing stored.
    func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) async -> GapFillResult {
      GapFillResult(stops: [], gaps: state.gaps, mark: mark(), asked: range)
    }

    /// Two days of posts lie below the stored ones, a second away; nothing older.
    func loadOlder(through: Int64, span: Int64, tapped: Bool, below: TimelineCursor?) async -> EndSliceResult {
      let slice = (through - span)...through
      guard !offline else { return EndSliceResult(slice: slice, outcome: .waiting(.offline)) }
      try? await Task.sleep(for: .seconds(1))
      let posts = FixtureTimeline.older(in: slice)
      stored(posts)
      return EndSliceResult(
        slice: slice, outcome: .answered(holes: false, cut: false), askedDownTo: slice.lowerBound, sent: true,
        posts: posts.count, mark: mark())
    }

    /// No relay: what the account writes is only stored.
    func publish(_ event: Event) {
      stored([event])
      if refuses { list(event, .refused) }
    }

    /// The fixture's own store is all the relays there are.
    func followList() -> FollowListAnswer {
      let lists = try? store.events(matching: Filter(authors: [account], kinds: [3], limit: 1))
      return lists?.first.map(FollowListAnswer.newest) ?? .none
    }

    func retry(_ id: EventID) {
      if let event = try? store.event(id: id) { list(event, .waiting) }
    }

    /// As the sync's: the event leaves the store, and a deletion nobody stores tells the timelines.
    func discard(_ id: EventID) {
      state.outbox[id] = nil
      publish()
      store.remove(id)
      let deletion = EventDraft(
        kind: 5, content: "", tags: [["e", id.hex]], createdAt: Int64(Date.now.timeIntervalSince1970))
      guard let deletion = try? FixtureData.writerKey.sign(deletion) else { return }
      for subscriber in storedSubscribers { subscriber.yield([deletion]) }
    }

    private func list(_ event: Event, _ progress: OutboxRelay.Progress) {
      let relay = OutboxRelay(
        relay: FixtureData.relays[0], progress: progress, reason: "blocked: only members may write to this relay")
      state.outbox[event.id] = OutboxItem(
        OutboxEntry(event: event, createdAt: event.createdAt, relays: [relay], isPlanned: true))
      publish()
    }

    func answerAuth(_ id: AuthQuestionID, _ answer: AuthAnswer) {
      state.authQuestions.removeAll { $0.id == id }
      publish()
    }

    private func stored(_ posts: [Event]) {
      store.add(posts)
      for subscriber in storedSubscribers { subscriber.yield(posts) }
    }

    func homeAuthors() -> [PublicKey]? { state.discovery.phase == .finished ? follows + [account] : nil }
    func lookUpProfiles(_ authors: [PublicKey]) -> Set<PublicKey> { [] }

    /// The store holds every fixture post already: what it lacks, no relay has.
    func lookUpNotes(_ ids: [EventID], hints: [EventID: NoteHints], tapped: Bool) -> NoteLookupResult {
      let found = Set(((try? store.events(matching: Filter(ids: ids))) ?? []).map(\.id))
      return NoteLookupResult(found: found, notFound: Set(ids).subtracting(found))
    }

    /// The store holds every fixture post already: a query asks nothing and ends complete at once.
    func query(_ spec: QuerySpec, readsLocal: Bool) -> AsyncStream<QueryUpdate> {
      let (stream, continuation) = AsyncStream.makeStream(of: QueryUpdate.self)
      let filter = Filter(
        authors: spec.authors.isEmpty ? nil : spec.authors, kinds: spec.kinds, tagValues: spec.tags)
      if readsLocal, let local = try? store.events(matching: filter) { continuation.yield(.local(local)) }
      continuation.yield(.ended(.complete))
      return stream
    }

    /// Every query is covered: the store holds all there is.
    func queryCoverage(_ spec: QuerySpec, leavingOut: Set<RelayURL>) -> [ClosedRange<Int64>] {
      [spec.since...(spec.until ?? .max)]
    }

    func storedEventsCountingMarks() -> StoredEvents {
      let (stream, continuation) = AsyncStream.makeStream(of: [Event].self)
      storedSubscribers.append(continuation)
      return StoredEvents(events: stream, marksBefore: marks)
    }

    func stop() {
      swap?.cancel()
      for subscriber in subscribers { subscriber.finish() }
      for subscriber in storedSubscribers { subscriber.finish() }
    }
    func setNetworkPath(_ status: NetworkPathStatus) {}
    func setMobileData(_ on: Bool) { state.mobileData = on }

    func states() -> AsyncStream<SyncState> {
      let (stream, continuation) = AsyncStream.makeStream(of: SyncState.self, bufferingPolicy: .bufferingNewest(1))
      subscribers.append(continuation)
      continuation.yield(state)
      return stream
    }

    func follow(lifecycle source: some ApplicationLifecycleSource) -> Task<Void, Never> { Task {} }

    private func publish() {
      for subscriber in subscribers { subscriber.yield(state) }
    }
  }
#endif
