import Foundation
import HomeTimeline
import NostrKit
import Observation
import RelayCore
import StoreCore
import SyncCore
import TimelineSources
import TimelineSpikeKit
import ZapCore

/// What others wrote to the account or did with its posts (docs/spec.md, "Mentions"), and how many of it are new.
/// `run()` shows what the store holds, follows what it inserts, asks the account's own relays for what they were not
/// asked for yet (`MentionsTimelineModel+Queries`), and returns when the task is cancelled or the sync stops. It runs
/// while its tab is hidden too, since the tab's badge counts; only the list then applies nothing.
///
/// The store does not say what is missing: it holds the replies of the people Home follows from long before anybody
/// asked for the others. So the list shows it down to where the relays were asked (`floor`), and below only once they
/// were asked there as well, or cannot be.
@MainActor @Observable
final class MentionsTimelineModel {
  /// `nil` until the run read the store. Another one once the user chose something else (`choose(_:)`).
  var source: HomeTimelineSource?
  /// What the user chose: which entries the list shows, and how those about one post stand together.
  var choice = MentionsChoice()
  /// The entries since the tab last showed its newest one, `countCap` at most.
  private(set) var newCount = 0
  /// Set when the store could not be read: the list shows what it has, and the screen says so.
  var problem: String?
  /// Everybody who did something with the post of a row, whom a sheet over the list shows.
  private let peopleList: PostPeople
  var people: PostDetailModel? { peopleList.model }
  @ObservationIgnored let session: AccountSession
  /// The number of the run: what an earlier one still waits for says nothing any more.
  @ObservationIgnored private(set) var runs = 0
  /// One for all runs: what an earlier one saved is written before a later one reads.
  @ObservationIgnored private var keeper: MentionMarkKeeper?
  /// Unix seconds now, and how long the tab waits on screen before it asks again.
  @ObservationIgnored let clock: @MainActor () -> Int64
  @ObservationIgnored private let pause: Duration
  @ObservationIgnored var marks = MentionMarks()
  /// Reads the store for the list, and is another one with each list.
  @ObservationIgnored var feed: MentionsFeed?
  @ObservationIgnored var store: (any EventStore & Sendable)?
  @ObservationIgnored var resolved: ResolversFeed?
  @ObservationIgnored var sync: (any AccountSync)?
  @ObservationIgnored private(set) var isOnScreen = false
  /// Hears up to which second the tab was read, and what it listed.
  @ObservationIgnored var wasRead: ((Int64, MentionsShown) -> Void)?
  @ObservationIgnored private var asking: Task<Void, Never>?
  /// The newest entry while the list shows it.
  @ObservationIgnored var newestShown: HomeOrder?
  @ObservationIgnored private var counts = 0

  /// What makes a zap of the account count, and the question for it that runs.
  @ObservationIgnored let zaps: OwnZapReceiver
  @ObservationIgnored var zapReceiver: ZapReceiver?
  @ObservationIgnored var askingForZapKey: Task<Void, Never>?

  // What the list shows of the store.
  /// What was chosen when it was made.
  @ObservationIgnored var listed = MentionsChoice()
  /// Makes it anew with what was chosen since, and the batches that came meanwhile, for the next one.
  @ObservationIgnored var remaking: Task<Void, Never>?
  @ObservationIgnored var meanwhile: [[Event]]?
  /// The second it reads down to, and the place it read down to; `moreStored`: a page ended there before that second.
  @ObservationIgnored var shownFrom: Int64 = 0
  @ObservationIgnored var readDown = TimelineCursor.below(second: 0)
  @ObservationIgnored var moreStored = false
  /// Entries stored below `readDown` while a page from there is read, which may have missed them.
  @ObservationIgnored var readingStored = false
  @ObservationIgnored var parked: [Event] = []

  // What the relays are asked.
  /// How far down the list goes, and the relays are asked for what it shows.
  @ObservationIgnored var floor: Int64 = 0
  @ObservationIgnored var relays: [RelayURL] = []
  @ObservationIgnored private(set) var lines: RelayLines
  /// The look for new entries that waits for its turn, for a relay or for the network, and the one that runs.
  @ObservationIgnored var owed: MentionLook?
  @ObservationIgnored var looking: Task<Void, Never>?
  /// How long that one waits, and the pull that waits for the next.
  @ObservationIgnored var round: PullRound?
  @ObservationIgnored var pull: PullRound?
  /// The run's first look has not ended: what it brings may be older than what shows by then, and is as new.
  @ObservationIgnored private var isFirstLook = true
  @ObservationIgnored var olderRunning = false
  @ObservationIgnored var olderSpan = MentionsTimelineModel.firstOlderSpan

  static let countCap = 100
  static let readProblem = String(localized: "Mentions could not read this device's store.")

  init(
    session: AccountSession, pause: Duration = .seconds(60),
    clock: @escaping @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970) }
  ) {
    self.session = session
    peopleList = PostPeople(session: session)
    zaps = OwnZapReceiver(writer: session.writer)
    self.pause = pause
    lines = RelayLines(session.pullHost)
    self.clock = clock
  }

  /// The tab's badge; `nil` without new entries.
  var badge: String? {
    guard newCount > 0 else { return nil }
    return newCount < Self.countCap ? "\(newCount)" : "\(Self.countCap - 1)+"
  }

  func run() async {
    reset()
    let opened: Opened
    do {
      guard let read = try await open() else { return }
      opened = read
    } catch {
      problem = Self.readProblem
      return
    }
    let (inputs, feed, page, rules) = (opened.inputs, opened.feed, opened.page, opened.mutes)
    guard !Task.isCancelled else { return }
    let list = makeList(page, feed: feed, mutes: rules)
    noteRead(page)
    (source, self.feed, sync) = (list, feed, inputs.sync)
    // They may have changed during the reads.
    if session.mutes.rules.version > rules.version { setMutes(session.mutes.rules) }
    if moreStored { list.setEnd(.more) }
    if isOnScreen { list.start() }
    let shown = { @MainActor [weak self] in [self?.source].compactMap(\.self) }
    let resolved = ProfileResolvers.connect(inputs.resolvers, to: shown)
    self.resolved = resolved
    list.resolverFeed = resolved
    let mode = ProfileResolvers.follow(inputs.sync, into: shown)
    let states = Task { await self.follow(inputs.sync) }
    defer {
      states.cancel()
      mode.cancel()
      resolved?.end()
    }
    await count()
    let run = runs
    for await batch in inputs.events where !batch.isEmpty {
      meanwhile?.append(batch)
      await show(batch)
    }
    if runs == run { source?.stop() }
  }

  private func reset() {
    runs += 1
    source?.stop()
    remaking?.cancel()
    (remaking, meanwhile) = (nil, nil)
    (source, feed, sync, problem, newestShown) = (nil, nil, nil, nil, nil)
    (relays, lines, owed, looking) = ([], RelayLines(session.pullHost), nil, nil)
    (isFirstLook, olderRunning) = (true, false)
    (readingStored, parked, olderSpan) = (false, [], Self.firstOlderSpan)
  }

  /// What a run begins with.
  private struct Opened {
    let inputs: ProfileTimelineInputs
    let feed: MentionsFeed
    let page: HomeStorePage
    /// Those the page was judged by.
    let mutes: MuteRules
  }

  private func open() async throws -> Opened? {
    guard let inputs = try await session.profileInputs() else { return nil }
    let keeper = try keeper ?? MentionMarkKeeper(store: session.mentionMarks(), account: session.account)
    self.keeper = keeper
    marks = try await keeper.load()
    (choice, listed) = (marks.choice, marks.choice)
    let now = clock()
    // Nobody starts with everything they ever got as new.
    let seen = marks.seen ?? .above(second: now)
    if marks.seen == nil { save(seen) }
    // The badge counts all that is new, so the list goes down to there as well.
    floor = min(now - MentionLook.deep.lead, seen.oldest(of: listed.shown.kinds).createdAt)
    shownFrom = floor
    let rules = session.mutes.rules
    zapReceiver = await zaps.known()
    store = inputs.store
    let feed = MentionsFeed(
      store: inputs.store, account: session.account, listing: listed.shown.kinds, mutes: rules, zaps: zapReceiver)
    return Opened(inputs: inputs, feed: feed, page: try await feed.page(below: nil, since: shownFrom), mutes: rules)
  }

  func makeList(_ page: HomeStorePage, feed: MentionsFeed, mutes rules: MuteRules) -> HomeTimelineSource {
    let list = HomeTimelineSource(
      mentionsOf: session.account, grouping: listed.grouping, mutes: rules, host: .display(pulls: session.pullHost))
    list.links = session.links
    session.writer.petnames.follow(list)
    // The first ones may come from several relays one after another: until the first look ended, the newest shows.
    list.opensAtNewest = true
    list.mutes.judge = { try? await feed.judge($0) }
    list.mutes.atPull = { [session] in session.refreshMutes() }
    list.mutes.current = { [session] in session.mutes.rules }
    list.profile?.actions = { [weak self, weak list] action in
      if let self, source === list { perform(action) }
    }
    // In a task of its own: a list that leaves the screen cancels its pull, not the query.
    list.refreshAction = { [weak self] pull in await Task { await self?.refresh(until: pull) }.value }
    list.start(page.events, context: page.context, cut: false, muted: page.muted)
    return list
  }

  private func perform(_ action: ProfileListAction) {
    switch action {
    case .loadOlder: Task { await loadOlder() }
    case .showsNewest(let newest):
      newestShown = newest
      markSeen()
    case .showPeople(let post, let part): peopleList.show(of: post, from: .at(part))
    case .expandBio, .showTab, .showPage, .loadHole, .loadNewer: break
    }
  }

  /// The sheet of them was closed.
  func peopleClosed() { peopleList.closed() }

  // MARK: Marks and badge

  private func save(_ seen: MentionsSeen) {
    marks.seen = seen
    saveMarks()
  }

  func saveMarks() { Task { [keeper, marks] in await keeper?.save(marks) } }

  func count() async {
    guard let feed, let seen = marks.seen else { return }
    counts += 1
    let asked = counts
    let count = try? await feed.newCount(after: seen, now: clock(), cap: Self.countCap)
    guard let count, asked == counts, newCount != count else { return }
    newCount = count
  }

  /// The tab shows its newest entry: what it lists was seen up to there, and nothing of what it leaves out. One dated later
  /// than now is seen only up to now, or it would hide what comes until its time.
  private func markSeen() {
    guard isOnScreen, !isFirstLook, let newestShown, let seen = marks.seen else { return }
    let now = clock()
    let newest =
      newestShown.createdAt > now
      ? TimelineCursor.above(second: now) : TimelineCursor(createdAt: newestShown.createdAt, id: newestShown.id)
    let all = seen.seeing(newest, of: listed.shown.kinds)
    guard all != seen else { return }
    save(all)
    wasRead?(newest.createdAt, listed.shown)
    Task { await count() }
  }

  /// A look ended, or cannot be had now.
  func looked() {
    isFirstLook = false
    source?.opened()
    markSeen()
  }

  // MARK: What the app says

  /// The account's mutes changed: what shows dims now, the rest follows at the next pull (`HomeTimelineSource+Mutes`);
  /// the badge follows at once.
  func setMutes(_ rules: MuteRules) {
    source?.setMutes(rules)
    people?.setMutes(rules)
    guard let feed else { return }
    Task {
      await feed.setMutes(rules)
      await count()
    }
  }

  /// The tab shows the list: `back` from a post or a profile opened from it, where it was left, or else opened. Then a
  /// list left at its newest entry opens at the newest again, not where that entry is now.
  func appeared(back: Bool = false) {
    isOnScreen = true
    if back {
      source?.showWaitingRows()
    } else {
      // It opens at the top: nobody is at a place that would change.
      if newestShown != nil || source?.readingAnchor == nil { source?.gatherRows() }
      if newestShown != nil { source?.jumpToNewest() } else { source?.showWaitingChanges() }
    }
    source?.start()
    asking?.cancel()
    asking = Task { [weak self, pause] in
      await self?.look(.recent)
      while true {
        // An entry dated later than now that shows since before: its time may have come.
        self?.markSeen()
        try? await Task.sleep(for: pause)
        guard !Task.isCancelled else { return }
        await self?.look(.recent, showsLate: false)
      }
    }
  }

  func disappeared() {
    isOnScreen = false
    asking?.cancel()
    source?.stop()
  }

  func appBecameActive() {
    Task { await look(.recent) }
  }

  /// A pull. It does not wait behind the look that runs: the relays that one still asks go on.
  func refresh(until pull: PullRound) async {
    self.pull = pull
    round?.hear(.ended)
    await look(.deep)
    self.pull = nil
    pull.hear(.ended)
    await pull.over()
  }
}
