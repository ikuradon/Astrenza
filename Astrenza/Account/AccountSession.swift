import Compose
import Foundation
import HomeTimeline
import MediaServerCore
import NostrKit
import Observation
import Pictures
import RelayCore
import RelayPool
import ResolverCore
import Resolvers
import Store
import StoreCore
import Sync
import SyncCore
import TimelineSources
import ZapCore

/// One account's sync while the app shows it: the stored discovery snapshot or discovery first, then the home sync once
/// it is asked for. It follows the app's lifecycle and the network path, and sets mobile data mode from the path and the
/// setting (R7).
@MainActor @Observable
final class AccountSession {
  let account: PublicKey
  private(set) var settings: SyncSettings
  private(set) var state = SyncState()
  /// Set when a restart could not make a new sync: the session then has no running sync until the app is relaunched.
  private(set) var syncProblem: String?
  /// Counts the home syncs started (a restart starts another): the Home tab runs its timeline for each.
  private(set) var homeStarts = 0
  /// Counts the newer discovery results that changed the running home sync's follows (decision 0002, "Launch from the
  /// stored discovery snapshot"): Home rebuilds its timeline for the newest once it is off screen or at the next pull.
  @ObservationIgnored private(set) var followsSwaps = 0
  /// Told after each follows swap (Home's timeline).
  @ObservationIgnored var followsSwapped: (@MainActor () -> Void)?
  @ObservationIgnored let backend: any AccountBackend
  @ObservationIgnored private(set) var sync: any AccountSync
  @ObservationIgnored private var tasks: [Task<Void, Never>] = []
  @ObservationIgnored private var lastPath: NetworkPathStatus?
  @ObservationIgnored private var wantsHome = false
  @ObservationIgnored private var homeStarted = false
  /// The sync's count of follow changes the timeline was built for (`DiscoveryState.followsChanges`).
  @ObservationIgnored private var followsChanges = 0
  @ObservationIgnored private(set) var stopped = false
  /// The link pages and picture sizes its lists learned: Home, its rebuilds and every profile start from them.
  @ObservationIgnored let keptLinks: KeptLinks
  var links: HomeLinkMemory { keptLinks.memory }
  /// What the account reacted to and reposted, for the action buttons of every list and a post's detail.
  let ownActivity: OwnActivityModel
  /// What Home does not need waits for its first posts.
  let homeFirst = HomeFirst()
  /// Whom "My relays only" leaves out, once a screen asked.
  let unseen = UnseenFollows()
  /// What the account writes: signed here, sent by the sync running now.
  let writer: AccountWriter
  /// What the account mutes, for every timeline and the settings.
  var mutes: MuteModel { writer.mutes }
  /// The account's preview server, and the way its pictures take.
  let mediaServer: MediaServerModel
  /// What the network of now means for pictures, for the user's own setting.
  @ObservationIgnored private(set) var pictureNetwork: PictureNetwork
  /// What the sync running now was told last of the network; nil before its first path.
  @ObservationIgnored private var told: ResolveNetwork?
  /// The keys that sign people's zap receipts, by their address: asked once per launch (`AccountSession+Zaps`).
  @ObservationIgnored var receiptKeys: [LightningAddress: PublicKey] = [:]
  /// The question for the account's own lists that runs.
  @ObservationIgnored private var ownListsQuery: Task<Void, Never>?
  /// Counts restarts: a restart that resumes after a newer one began, or after `stop()`, does nothing more.
  @ObservationIgnored private var restarts = 0

  init(account: PublicKey, backend: any AccountBackend) throws {
    self.account = account
    self.backend = backend
    keptLinks = KeptLinks(file: backend.linkFile(for: account))
    ownActivity = OwnActivityModel(account: account)
    writer = AccountWriter(account: account, activity: ownActivity, backend: backend)
    let settings = backend.settings(for: account)
    self.settings = settings
    sync = try backend.makeSync(account: account, settings: settings)
    pictureNetwork = PictureNetwork(mobileData: settings.mobileData, isConstrained: false)
    // After the sync: the store opens for an account that is being looked up only then.
    mediaServer = MediaServerModel(writer: writer, network: pictureNetwork)
    mediaServer.changed = { [weak self] in await self?.pictureLoadingChanged() }
  }

  /// Follows the sync's states, the lifecycle and the network path, then runs discovery (the entry screen), or, with
  /// `snapshot`, starts from the stored discovery snapshot when there is a usable one (the account screen).
  func start(snapshot: Bool = false) async {
    let sync = sync
    Task { [mutes] in await mutes.load() }
    let states = await sync.states()
    guard isCurrent(sync) else { return }
    await writer.attach(sync)
    guard isCurrent(sync) else { return }
    tasks.append(
      Task { [weak self] in
        for await state in states { await self?.apply(state, from: sync) }
      })
    let lifecycle = await sync.follow(lifecycle: backend.lifecycle)
    guard isCurrent(sync) else {
      lifecycle.cancel()
      return
    }
    tasks.append(lifecycle)
    let paths = backend.networkPaths()
    tasks.append(
      Task { [weak self] in
        for await path in paths { await self?.apply(path, to: sync) }
      })
    if snapshot {
      await sync.launch()
    } else {
      await sync.discover()
    }
  }

  /// Starts the home sync once discovery has finished (at once when it already has).
  func startHome() async {
    wantsHome = true
    await startHomeIfReady()
  }

  /// What the Home timeline reads for the home sync running now: the sync, its authors, the store, and the events the
  /// store inserts from now on (subscribed before anything is read, so nothing stored in between is missed). `nil` when
  /// the session stopped or a restart replaced the sync meanwhile. The mutes and what was kept of links are read by then
  /// (`mutes.rules`, `links`).
  /// `timeline`: the user's own one in Home's place, which has its own reading position; `own`: the sync of its posts,
  /// when they are not Home's.
  func timelineInputs(
    for timeline: UserTimeline? = nil, own: (any OwnTimelineSync)? = nil
  ) async throws -> HomeTimelineInputs? {
    let sync = sync
    let stored = await sync.storedEventsCountingMarks(seenOn: timeline?.subject?.seenOn ?? [])
    let authors = if let own { await own.authors() } else { await sync.homeAuthors() }
    await mutes.load()
    await keptLinks.opened()
    guard isCurrent(sync), authors != nil || timeline?.subject?.asked != nil else { return nil }
    return HomeTimelineInputs(
      sync: own ?? sync, authors: authors, events: stored.events, marksBefore: stored.marksBefore,
      store: try backend.timelineStore(for: account),
      positions: try timeline.map { try backend.timelines(for: account).position(in: $0.place, of: account) }
        ?? backend.positionStore(for: account),
      resolvers: backend.makeResolvers(for: sync, pictures: mediaServer.route))
  }

  /// Reads the posts of `timeline`, which has posts of its own, beside Home, until it is closed. `nil` when the session
  /// stopped or a restart replaced the sync meanwhile.
  func open(_ subject: TimelineSubject, of timeline: UserTimeline) async -> (any OwnTimelineSync)? {
    let sync = sync
    let place = try? backend.timelines(for: account).position(in: timeline.place, of: account)
    let own = await sync.open(subject, shownDownTo: Self.floor(of: place))
    guard isCurrent(sync) else {
      await own.close()
      return nil
    }
    return own
  }

  /// How far down the timeline went when it was left. Off the main actor, as the lists read their places.
  private nonisolated static func floor(of place: (any HomePositionStore)?) async -> Int64? {
    (try? place?.homePosition())?.floor
  }

  /// What a profile or a post's detail reads for the sync running now (decision 0002, "Profiles"): the sync, the
  /// store, the events the store inserts from now on (subscribed before anything is read) and resolvers of its own.
  /// `nil` when the session stopped or a restart replaced the sync meanwhile. The mutes and what was kept of links are
  /// read by then (`mutes.rules`, `links`).
  func profileInputs() async throws -> ProfileTimelineInputs? {
    let sync = sync
    let stored = await sync.storedEventsCountingMarks()
    await mutes.load()
    await keptLinks.opened()
    guard isCurrent(sync) else { return nil }
    return ProfileTimelineInputs(
      sync: sync, events: stored.events, store: try backend.timelineStore(for: account),
      resolvers: backend.makeResolvers(for: sync, pictures: mediaServer.route))
  }

  /// A pull to refresh in any list: mutes that ended by now end at once, and the account's list from other apps is asked
  /// for again. Returns the rules now; a newer list reaches the timelines through `mutes.updates()`.
  @discardableResult
  func refreshMutes() -> MuteRules {
    askForOwnLists(isPull: true)
    return mutes.recompile()
  }

  /// Nothing else asks for the mute list (NIP-51, kind 10000), the relays the account searches on (kind 10007), the relays
  /// for messages (kind 10050), the picture servers (kind 10063) and its emoji (kind 10030). The store keeps the newest of each, whatever a relay
  /// sends.
  private func askForOwnLists(isPull: Bool = false) {
    let sync = sync
    let kinds = [
      MuteItem.listKind, RelayLists.searchListKind, RelayLists.messageRelayKind, PictureServer.listKind,
      EmojiLists.listKind,
    ]
    let spec = QuerySpec(authors: [account], kinds: kinds, pages: 1, recordsCoverage: false)
    ownListsQuery?.cancel()
    ownListsQuery = Task { [weak self] in
      for await case .ended in await sync.query(spec, readsLocal: false) { break }
      guard let self, !Task.isCancelled, isCurrent(sync) else { return }
      await mutes.readList(isPull: isPull)
    }
  }

  func stop() async {
    guard !stopped else { return }
    stopped = true
    mediaServer.close()
    ownListsQuery?.cancel()
    for task in tasks { task.cancel() }
    tasks = []
    // Before the account can be removed or opened again.
    await keptLinks.close()
    // Before the sync, which may wait for a signature.
    await writer.remote.close()
    await writer.wallet.close()
    await sync.stop()
  }

  /// Saves the settings. A changed mobile data mode applies at once, and the sync reads neither the relay searches go
  /// to nor what folds; any other change restarts the sync with them (from the stored discovery snapshot with discovery
  /// in the background, else discovery first; then the home sync if it ran).
  func apply(_ new: SyncSettings) async throws {
    try backend.save(new, for: account)
    var unread = new
    (unread.mobileDataMode, unread.searchRelay) = (settings.mobileDataMode, settings.searchRelay)
    unread.spamFolding = settings.spamFolding
    let restart = unread != settings
    settings = new
    if restart {
      await restartSync()
    } else if let lastPath, lastPath.available {
      setPictureNetwork(for: lastPath)
      await tellNetwork(to: sync, settles: false)
    }
  }

  /// The first question a relay waits with, for the banner on Home.
  var relayQuestion: RelayQuestion? {
    state.authQuestions.first.map { RelayQuestion(question: $0, sync: sync) }
  }

  func mobileData(for path: NetworkPathStatus) -> Bool {
    settings.mobileData(constrained: path.isConstrained, expensive: path.isExpensive)
  }

  private func setPictureNetwork(for path: NetworkPathStatus) {
    pictureNetwork = PictureNetwork(mobileData: mobileData(for: path), isConstrained: path.isConstrained)
    mediaServer.route.setNetwork(pictureNetwork)
  }

  /// Mobile data mode, and whether pictures and link pages wait for a tap: through the account's preview server they load
  /// there too. How many relays are read follows at once when the user chose so, and a while later on another network.
  private func tellNetwork(to target: any AccountSync, settles: Bool = true) async {
    let network = ResolveNetwork(
      mobileData: pictureNetwork != .wifi, picturesWait: mediaServer.route.status.loading.waitsForTap)
    told = network
    await target.setMobileData(network.mobileData, picturesWait: network.picturesWait, settles: settles)
  }

  /// A server came, went or takes this phone no longer.
  private func pictureLoadingChanged() async {
    guard !stopped, let told, told.picturesWait != mediaServer.route.status.loading.waitsForTap else { return }
    await tellNetwork(to: sync)
  }

  /// Stops the sync and starts a new one with the current settings. Only the latest restart makes a sync, and none is
  /// made once the session stopped: the checks after each suspension see a newer restart or `stop()`.
  private func restartSync() async {
    guard !stopped else { return }
    restarts += 1
    let restart = restarts
    for task in tasks { task.cancel() }
    tasks = []
    await sync.stop()
    guard !stopped, restart == restarts else { return }
    let replacement: any AccountSync
    do {
      replacement = try backend.makeSync(account: account, settings: settings)
    } catch {
      syncProblem = String(
        localized: "The sync could not restart with the new settings. Relaunch the app to try again.")
      return
    }
    syncProblem = nil
    sync = replacement
    told = nil
    homeStarted = false
    followsChanges = 0
    state = SyncState()
    await start(snapshot: true)
    guard isCurrent(replacement) else { return }
    if let lastPath { await apply(lastPath, to: replacement) }
    await startHomeIfReady()
  }

  /// The session still runs this sync (no restart replaced it and the session did not stop).
  private func isCurrent(_ candidate: any AccountSync) -> Bool {
    candidate === sync && !stopped
  }

  private func apply(_ state: SyncState, from source: any AccountSync) async {
    guard isCurrent(source) else { return }
    self.state = state
    writer.follow(state.outbox, state.deliveries)
    // The home sync moved to a newer result with other follows: Home builds its timeline again for them.
    if homeStarted, state.discovery.followsChanges != followsChanges {
      followsChanges = state.discovery.followsChanges
      followsSwaps += 1
      followsSwapped?()
    }
    await startHomeIfReady()
  }

  /// Mobile data mode is set before the path, so a path that comes back on a metered link never plans with the normal
  /// budget first. An unavailable path says nothing about the link, so the last decision stays (R7).
  private func apply(_ path: NetworkPathStatus, to target: any AccountSync) async {
    guard isCurrent(target) else { return }
    lastPath = path
    mediaServer.isOnline = path.available
    if path.available {
      setPictureNetwork(for: path)
      await tellNetwork(to: target)
    }
    guard isCurrent(target) else { return }
    await target.setNetworkPath(path)
  }

  private func startHomeIfReady() async {
    guard wantsHome, !homeStarted, !stopped, state.discovery.phase == .finished else { return }
    homeStarted = true
    ResolverDisplay.shared.ownRelaysOnly = settings.mode == .ownRelays
    followsChanges = state.discovery.followsChanges
    let sync = sync
    await followOwnActivity(sync)
    guard isCurrent(sync) else { return }
    await sync.startHome(discoversLater: !homeFirst.isOver)
    homeStarts += 1
    tasks.append(homeFirst.then { await sync.homeOpened() })
    askForOwnLists()
  }

  /// The action buttons follow what the account does, from before the home sync stores anything: what is stored while
  /// they wait for Home is kept for them. A store that cannot be opened is said on Home, which reads the same one.
  private func followOwnActivity(_ sync: any AccountSync) async {
    let events = await sync.storedEventsCountingMarks().events
    guard isCurrent(sync), let store = try? backend.timelineStore(for: account) else { return }
    tasks.append(homeFirst.then { [ownActivity] in await ownActivity.follow(store: store, events: events) })
  }
}

extension AccountSession {
  /// Once the account's relays are known.
  func lookForUnseenFollows() {
    guard !stopped, let account = state.discovery.account else { return }
    unseen.look(with: sync, account: account)
  }

  /// One step of a clean-up by the sync running now (`Sync.cleanUp`); nil when nothing was deleted for want of one.
  func cleanUp(_ policy: @escaping @Sendable () async -> RetentionPolicy?) async -> RetentionReport? {
    stopped ? nil : await sync.cleanUp(policy)
  }

  func makeTimelines() -> TimelinesModel {
    TimelinesModel(
      account: account, store: try? backend.timelines(for: account), events: try? backend.timelineStore(for: account),
      lists: writer.lists, readsOwnRelaysOnly: { [weak self] in self?.settings.mode == .ownRelays },
      searchRelays: { [weak self] in self?.searchRelays(list: $0) },
      lookUp: { [weak self] address throws(AccountEntry.Failure) in
        guard let self else { throw .unrecognised }
        return try await lookUp(address: address)
      })
  }

  /// Whom a NIP-05 address names, asked from its domain.
  func lookUp(address: String) async throws(AccountEntry.Failure) -> PublicKey { try await backend.resolve(address) }

  /// What anybody's posts, a hashtag's or those a search found, are folded by (docs/spec.md, "Search and hashtags"): as
  /// strongly as the settings say, by the newest follow list the store has. `nil` without one: nobody could be told
  /// from a stranger. Not by `homeAuthors()`: a discovery that found no list ends with the account alone.
  func spamRules(hashtags: [String] = []) async -> SpamRules? {
    let folding = settings.spamFolding
    guard folding != .off else { return .off }
    guard let store = try? backend.timelineStore(for: account),
      let list = await Self.followList(of: account, in: store)
    else { return nil }
    return SpamRules(
      known: Set(RelayLists.follows(contactList: list)).union([account]), hashtags: hashtags,
      foldsManyPosts: folding == .strong)
  }

  @concurrent
  private nonisolated static func followList(
    of account: PublicKey, in store: any EventStore & Sendable
  ) async -> Event? {
    let filter = Filter(authors: [account], kinds: [RelayLists.contactListKind], limit: 1)
    return try? store.events(matching: filter).first
  }
}
