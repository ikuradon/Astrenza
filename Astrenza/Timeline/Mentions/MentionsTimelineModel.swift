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
  /// `nil` until the run read the store.
  private(set) var source: HomeTimelineSource?
  /// The entries since the tab last showed its newest one, `countCap` at most.
  private(set) var newCount = 0
  /// Set when the store could not be read: the list shows what it has, and the screen says so.
  var problem: String?
  /// Everybody who did something with the post of a row, whom a sheet over the list shows.
  private(set) var people: PostDetailModel?
  @ObservationIgnored private var peopleRun: Task<Void, Never>?
  @ObservationIgnored let session: AccountSession
  /// One for all runs: what an earlier one saved is written before a later one reads.
  @ObservationIgnored private var keeper: MentionMarkKeeper?
  /// Unix seconds now, and how long the tab waits on screen before it asks again.
  @ObservationIgnored let clock: @MainActor () -> Int64
  @ObservationIgnored private let pause: Duration
  @ObservationIgnored private(set) var marks = MentionMarks()
  @ObservationIgnored var feed: MentionsFeed?
  @ObservationIgnored var sync: (any AccountSync)?
  @ObservationIgnored private var isOnScreen = false
  @ObservationIgnored private var asking: Task<Void, Never>?
  /// The newest entry while the list shows it.
  @ObservationIgnored private var newestShown: HomeOrder?
  @ObservationIgnored private var counts = 0

  /// What makes a zap of the account count, and the question for it that runs.
  @ObservationIgnored let zaps: OwnZapReceiver
  @ObservationIgnored var zapReceiver: ZapReceiver?
  @ObservationIgnored var askingForZapKey: Task<Void, Never>?

  // What the list shows of the store.
  /// The second it reads down to, and the place it read down to; `moreStored`: a page ended there before that second.
  @ObservationIgnored var shownFrom: Int64 = 0
  @ObservationIgnored var readDown = TimelineCursor.below(second: 0)
  @ObservationIgnored var moreStored = false
  /// Entries stored below `readDown` while a page from there is read, which may have missed them.
  @ObservationIgnored private var readingStored = false
  @ObservationIgnored private var parked: [Event] = []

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
    source?.stop()
    (source, feed, sync, problem, newestShown) = (nil, nil, nil, nil, nil)
    (relays, lines, owed, looking) = ([], RelayLines(session.pullHost), nil, nil)
    (isFirstLook, olderRunning) = (true, false)
    (readingStored, parked, olderSpan) = (false, [], Self.firstOlderSpan)
    let rules: MuteRules
    let inputs: ProfileTimelineInputs
    let page: HomeStorePage
    let feed: MentionsFeed
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
      let keeper = try keeper ?? MentionMarkKeeper(store: session.mentionMarks(), account: session.account)
      self.keeper = keeper
      marks = try await keeper.load()
      let now = clock()
      // Nobody starts with everything they ever got as new.
      if marks.seen == nil { save(.above(second: now)) }
      // The badge counts all that is new, so the list goes down to there as well.
      floor = min(now - MentionLook.deep.lead, marks.seen?.createdAt ?? now)
      shownFrom = floor
      rules = session.mutes.rules
      zapReceiver = await zaps.known()
      feed = MentionsFeed(store: inputs.store, account: session.account, mutes: rules, zaps: zapReceiver)
      page = try await feed.page(below: nil, since: shownFrom)
    } catch {
      problem = Self.readProblem
      return
    }
    guard !Task.isCancelled else { return }
    let list = makeList(page, feed: feed, mutes: rules)
    noteRead(page)
    (source, self.feed, sync) = (list, feed, inputs.sync)
    // They may have changed during the reads.
    if session.mutes.rules.version > rules.version { setMutes(session.mutes.rules) }
    if moreStored { list.setEnd(.more) }
    if isOnScreen { list.start() }
    let resolved = ProfileResolvers.connect(inputs.resolvers, to: [list])
    let mode = ProfileResolvers.follow(inputs.sync, into: [list])
    let states = Task { await self.follow(inputs.sync) }
    defer {
      states.cancel()
      mode.cancel()
      resolved?.end()
    }
    await count()
    for await batch in inputs.events where !batch.isEmpty { await show(batch) }
    list.stop()
  }

  private func makeList(_ page: HomeStorePage, feed: MentionsFeed, mutes rules: MuteRules) -> HomeTimelineSource {
    let list = HomeTimelineSource(mentionsOf: session.account, mutes: rules, host: .display(pulls: session.pullHost))
    list.links = session.links
    // The first ones may come from several relays one after another: until the first look ended, the newest shows.
    list.opensAtNewest = true
    list.mutes.judge = { try? await feed.judge($0) }
    list.mutes.atPull = { [session] in session.refreshMutes() }
    list.profile?.actions = { [weak self] in self?.perform($0) }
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
    case .showPeople(let post, let part): showPeople(of: post, from: part)
    case .expandBio, .showTab, .showPins, .loadHole: break
    }
  }

  private func showPeople(of post: EventID, from part: PostReactionsPart) {
    let people = PostDetailModel(session: session, post: post, people: part)
    self.people = people
    peopleRun?.cancel()
    peopleRun = Task { await people.run() }
  }

  /// The sheet of them was closed.
  func peopleClosed() {
    peopleRun?.cancel()
    (people, peopleRun) = (nil, nil)
  }

  // MARK: The store

  /// A batch the store inserted: the entries down to where the list read, and with them whatever a shown row waits for.
  /// Those below come with the page that reads there.
  private func show(_ batch: [Event]) async {
    guard let feed, let source else { return }
    if batch.contains(where: { $0.kind == 0 && $0.pubkey == session.account }) { askForZapKey() }
    let counts = batch.contains { $0.kind == 5 || source.materializer.waitsForCard($0.id) }
    guard let page = try? await feed.judged(batch) else {
      problem = Self.readProblem
      return
    }
    guard self.feed === feed else { return }
    if readingStored { parked += page.events.filter { !isRead($0) } }
    source.receive(page.events.filter(isRead), context: page.context, muted: page.muted)
    if counts || !page.events.isEmpty { await count() }
  }

  private func isRead(_ event: Event) -> Bool { !readDown.lists(before: TimelineCursor(event)) }

  private func noteRead(_ page: HomeStorePage) {
    moreStored = page.cut
    readDown = page.cut ? page.events.last.map { TimelineCursor($0) } ?? readDown : .below(second: shownFrom)
  }

  /// The next stored entries, down to `shownFrom`, and how many came. `nil` when the store cannot be read.
  func readOn(_ feed: MentionsFeed) async -> Int? {
    readingStored = true
    let page = try? await feed.page(below: readDown, since: shownFrom)
    guard self.feed === feed else { return nil }
    readingStored = false
    let waiting = parked
    parked = []
    guard let page else {
      problem = Self.readProblem
      return nil
    }
    noteRead(page)
    source?.receive(page.events, context: page.context, muted: page.muted)
    let missed = waiting.filter(isRead)
    if !missed.isEmpty { await show(missed) }
    return page.events.count + missed.count
  }

  /// The newest stored entries again: a look's end may be heard before the batches it stored.
  func readNewest(_ feed: MentionsFeed) async {
    guard let page = try? await feed.page(below: nil, since: shownFrom), self.feed === feed else { return }
    source?.receive(page.events.filter(isRead), context: page.context, muted: page.muted)
  }

  // MARK: Marks and badge

  private func save(_ seen: TimelineCursor) {
    marks.seen = seen
    Task { [keeper, marks] in await keeper?.save(marks) }
  }

  func count() async {
    guard let feed, let seen = marks.seen else { return }
    counts += 1
    let asked = counts
    let count = try? await feed.newCount(after: seen, now: clock(), cap: Self.countCap)
    guard let count, asked == counts, newCount != count else { return }
    newCount = count
  }

  /// The tab shows its newest entry. One dated later than now is seen only up to now, or it would hide what comes until
  /// its time.
  private func markSeen() {
    guard isOnScreen, !isFirstLook, let newestShown, let seen = marks.seen else { return }
    let now = clock()
    let newest =
      newestShown.createdAt > now
      ? TimelineCursor.above(second: now) : TimelineCursor(createdAt: newestShown.createdAt, id: newestShown.id)
    guard newest.lists(before: seen) else { return }
    save(newest)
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
    } else if newestShown != nil {
      source?.jumpToNewest()
    } else {
      source?.showWaitingChanges()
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

extension TimelineCursor {
  /// The place right above everything of `second`, and the one right below it.
  static func above(second: Int64) -> TimelineCursor { TimelineCursor(createdAt: second, id: edge("0")) }
  static func below(second: Int64) -> TimelineCursor { TimelineCursor(createdAt: second, id: edge("f")) }

  private static func edge(_ digit: String) -> EventID {
    guard let id = EventID(hex: String(repeating: digit, count: 64)) else { preconditionFailure("an event id's edge") }
    return id
  }
}
