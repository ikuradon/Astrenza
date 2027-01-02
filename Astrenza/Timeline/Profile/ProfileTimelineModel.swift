import Foundation
import HomeTimeline
import NostrKit
import Observation
import RelayCore
import StoreCore
import SyncCore
import TimelineSources
import TimelineSpikeKit

/// A profile screen's lists for one author (decision 0002, "Profiles"): `run()` builds a list for each tab
/// from the author's stored posts down to what coverage proves (`ProfileCoverage`), then runs the author's newest
/// posts and lists queries, shows every batch the store inserts above the shown floor, and returns when the task is
/// cancelled or the sync stops. After each query's end the coverage is read again: the floor only falls, and the posts
/// it newly proves append. Near its end the list asks for the next older posts by itself, the stored ones first; near a
/// stretch whose posts may be missing (a hole of the coverage) it asks for that stretch, and no row marks it. The
/// newest posts show once their query ended, and at a pull. Only the list shown applies its changes, once per display
/// frame, while the screen is on screen; the others wait, and one shows with the header where it was in the list left.
///
/// The author's lists are asked for before the store is read. A stored header is held back for the answer, for
/// `Times.header` at most, so that it does not change before the reader's eyes; one with nothing stored shows at once.
///
/// A hashtag's list (docs/spec.md, "Search and hashtags") is the same with one list, no header, and no author whose
/// profile and relays would be asked for: its posts come from the account's own read relays.
@MainActor @Observable
final class ProfileTimelineModel {
  let subject: PostListSubject
  private(set) var tab = ProfileListTab.posts
  /// Empty until the run built them; a hashtag has one list, `posts`.
  private var made: [ProfileListTab: HomeTimelineSource] = [:]
  /// The author's lists were answered, or waited for as long as they may be.
  private var isSettled = false
  /// The lists wait for that: a stored profile stands in the header.
  @ObservationIgnored private var holdsHeader = false
  /// Set when the store could not be read: the list shows what it has, and the screen says so.
  var problem: String?
  @ObservationIgnored let session: AccountSession
  @ObservationIgnored private let mutant: HomeTimelineMutant?
  @ObservationIgnored private var visible = false
  @ObservationIgnored var feed: ProfileFeed?
  @ObservationIgnored var sync: (any AccountSync)?
  /// The shown floor, the coverage last read and its holes (`ProfileCoverage`).
  @ObservationIgnored var coverage: ProfileCoverage
  /// The post below which the store holds more the lists may show: the next older posts are read from there, and only
  /// then asked. `nil`: they hold every one.
  @ObservationIgnored var storedBelow: TimelineCursor?
  /// The newest posts query ended with an answer: until then the end row's tap asks the newest again, not older posts.
  @ObservationIgnored var newestAnswered = false
  /// The newest posts query runs; one asked again while it runs (the author's relays changed) runs after it.
  @ObservationIgnored var newestRunning = false
  @ObservationIgnored var newestAgain = false
  /// The query itself, the pull it runs for, and that a pull wants it asked anew.
  @ObservationIgnored var newestQuery: Task<QueryEnd?, Never>?
  @ObservationIgnored var newestPull: PullRound?
  @ObservationIgnored var newestAnew = false
  /// The pulls that wait for the newest posts query that runs.
  @ObservationIgnored var newestWaiters: [CheckedContinuation<Void, Never>] = []
  /// The next older posts are read or asked. `olderUntil`: a query of them runs, up to this second, and the stored
  /// posts it brings show as they arrive.
  @ObservationIgnored var olderRunning = false
  @ObservationIgnored var olderUntil: Int64?
  /// The holes to ask for, one after another, and whether one is asked now.
  @ObservationIgnored var holesToLoad: [ClosedRange<Int64>] = []
  @ObservationIgnored var holeRunning = false
  /// The last posts query the end row stands for ended complete: only then can it say "No older posts found".
  @ObservationIgnored var complete = false
  /// Why the last posts query the end row stands for failed.
  @ObservationIgnored var failure: String?
  /// The author's write relays the stored lists named when the lists were last read (`QueryPlanner.writeRelays`).
  @ObservationIgnored var writeRelays: [RelayURL] = []
  /// The query ends received and handled so far, each handled after the one before (`refreshing`). Only tests read
  /// the counts.
  @ObservationIgnored var endsReceived = 0
  @ObservationIgnored var endsHandled = 0
  @ObservationIgnored var refreshing: Task<Void, Never>?
  /// Pushes one of the person's other lists on the stack this profile is on (`AccountTabsModel`).
  @ObservationIgnored var openPage: (ProfilePage) -> Void = { _ in }
  /// As they were read last.
  @ObservationIgnored var pins = ProfilePins.none

  enum Times {
    /// How long a stored header is held back for the newest profile, from the tap on. The screen slides in meanwhile.
    static let header = Duration.milliseconds(300)
    /// How long what comes later takes to fade in, in seconds.
    static let fade = 0.2
  }

  static let readProblem = String(localized: "The posts could not be read from this device's store.")

  init(session: AccountSession, subject: PostListSubject, mutant: HomeTimelineMutant? = nil) {
    self.session = session
    self.subject = subject
    self.mutant = mutant
    coverage = ProfileCoverage(mutant: mutant)
  }

  convenience init(session: AccountSession, author: PublicKey, mutant: HomeTimelineMutant? = nil) {
    self.init(session: session, subject: .author(author), mutant: mutant)
  }

  /// Whose profile it is; `nil` for a hashtag's list.
  var author: PublicKey? {
    if case .author(let author) = subject { author } else { nil }
  }

  /// The list shown; `nil` before it is made, and while its header is held back.
  var shown: HomeTimelineSource? {
    guard isSettled || !holdsHeader else { return nil }
    return made[tab]
  }
  var lists: [HomeTimelineSource] { ProfileListTab.allCases.compactMap { made[$0] } }
  var posts: HomeTimelineSource? { made[.posts] }
  var replies: HomeTimelineSource? { made[.replies] }

  /// The header's profile and follow count, the author's relay list and their pinned posts: one page, no coverage (a
  /// lookup).
  static func listsSpec(_ author: PublicKey) -> QuerySpec {
    QuerySpec(
      authors: [author], kinds: [0, 3, RelayLists.relayListKind, PinList.kind], pages: 1, recordsCoverage: false)
  }

  func run() async {
    for list in lists { list.stop() }
    (made, feed, sync, problem, refreshing) = ([:], nil, nil, nil, nil)
    (coverage, newestAnswered, newestRunning, newestAgain) = (ProfileCoverage(mutant: mutant), false, false, false)
    (olderRunning, olderUntil, complete, failure, writeRelays) = (false, nil, false, nil, [])
    (storedBelow, holesToLoad, holeRunning) = (nil, [], false)
    (isSettled, holdsHeader) = (false, false)
    let limit = Task { await holdHeader() }
    defer { limit.cancel() }
    guard let inputs = await inputs() else { return }
    // Beside the reading: with a quick relay the newest profile is there before the header shows.
    let question = author.map { author in
      Task.immediate { await ended(Self.listsSpec(author), on: inputs.sync) }
    }
    defer { question?.cancel() }
    let rules = session.mutes.rules
    let feed = ProfileFeed(store: inputs.store, subject: subject, mutes: rules, spam: await spamRules())
    let (header, page) = await readStored(feed, sync: inputs.sync)
    let pins = author == nil ? nil : try? await feed.pins()
    guard !Task.isCancelled else { return }
    let tabs = author == nil ? [.posts] : ProfileListTab.allCases
    made = tabs.reduce(into: [:]) { $0[$1] = makeList($1, header: header, page: page, feed: feed, mutes: rules) }
    let own = lists
    holdsHeader = header?.profile != nil
    (self.feed, sync) = (feed, inputs.sync)
    if let pins { take(pins) }
    // They may have changed during the reads.
    if session.mutes.rules.version > rules.version { setMutes(session.mutes.rules) }
    // The first frame shows the end row loading while the newest query runs (and fills an empty list).
    let began = beginNewest()
    updateEnd()
    if visible { shown?.start() }
    let resolved = ProfileResolvers.connect(inputs.resolvers, to: own)
    let mode = ProfileResolvers.follow(inputs.sync, into: own)
    defer {
      mode.cancel()
      resolved?.end()
    }
    let newest = Task { if began { await self.finishNewest() } }
    let lookup = Task { await self.runLists(question) }
    let retry = Task { await self.retryNewest(after: inputs.sync) }
    defer {
      newest.cancel()
      lookup.cancel()
      retry.cancel()
    }
    for await batch in inputs.events where !batch.isEmpty { await show(batch) }
    // Its own lists only: a run started again (a new sync) may have built the next ones before this one ended.
    for list in own { list.stop() }
  }

  /// The session's, once it has one; `nil` when it ended, or its store cannot be read.
  private func inputs() async -> ProfileTimelineInputs? {
    do {
      return try await session.profileInputs()
    } catch {
      problem = Self.readProblem
      return nil
    }
  }

  private func holdHeader() async {
    await session.pullHost.wait(Times.header)
    if !Task.isCancelled { settle() }
  }

  /// The header shows from now on, whatever comes later.
  func settle() {
    guard !isSettled else { return }
    isSettled = true
    if holdsHeader, visible { shown?.start() }
  }

  /// A batch the store inserted: the subject's posts the coverage shows (`ProfileCoverage.shows`) or an older query
  /// running asks, not those below what the lists read of the store (they come with the next page), and everything that
  /// is no post (profiles, contact lists, deletions) as it is. Only the subject's posts and deletions, and the notes a
  /// shown card (a quote's, a repost's) waits for, read context from the store: the Profile tab sees every batch of the
  /// home sync. A waited note's author's stored kind 0 names its card: a stored event is not fed again. A waited note
  /// that is no row here (another author's, or one below the floor: a quoted or reposted note is often older than the
  /// post) fills its cards as context, never as a post.
  private func show(_ batch: [Event]) async {
    guard let feed else { return }
    // First: a pinned post that was deleted makes way for the next one, and its row never says "deleted".
    if changesPins(batch) {
      await readPins()
      // Pinned by a tap here: whoever tapped looks for it. What another device pinned waits.
      if let pins = session.writer.writtenPins, batch.contains(where: { $0.id == pins }) { posts?.showWaitingPins() }
    }
    let (coverage, olderUntil, read) = (coverage, olderUntil, storedBelow?.createdAt ?? .min)
    func shows(_ time: Int64) -> Bool {
      time >= read && (coverage.shows(time) || olderUntil.map { time <= $0 } == true)
    }
    func isPost(_ event: Event) -> Bool { event.kind == 1 || event.kind == 6 }
    let events = batch.filter { !isPost($0) || (subject.holds($0) && shows($0.createdAt)) }
    let listed = Set(events.map(\.id))
    let targets = batch.filter { event in
      !listed.contains(event.id) && lists.contains { $0.materializer.waitsForCard(event) }
    }
    guard !events.isEmpty || !targets.isEmpty else { return }
    let shown = events.filter { isPost($0) || ($0.kind == 5 && subject.holds($0)) } + targets
    var judged: HomeStorePage?
    if !shown.isEmpty {
      do {
        judged = try await feed.judged(shown)
      } catch {
        problem = Self.readProblem
        judged = HomeStorePage(events: shown, context: [], cut: false)
      }
    }
    let named = (try? await feed.named(in: batch)) ?? []
    guard self.feed === feed else { return }
    for list in lists { list.receive(events, context: targets + named + (judged?.context ?? []), muted: judged?.muted) }
    showWrittenProfile(batch)
  }

  /// What the lists start with: the header from the stored lists, and the stored posts down to the shown floor.
  private func readStored(_ feed: ProfileFeed, sync: any AccountSync) async -> (ProfileHeader?, HomeStorePage) {
    var header = author.map { ProfileHeader(author: $0, reader: session.account) }
    if let author {
      let stored = (try? await feed.lists()) ?? []
      _ = header?.ingest(stored)
      header?.isAwaited = true
      writeRelays = QueryPlanner.writeRelays(of: author, lists: stored)
    }
    _ = coverage.take(await sync.queryCoverage(subject.spec(), leavingOut: []))
    do {
      let page = try await feed.posts(since: coverage.shownFrom)
      noteRead(page)
      return (header, page)
    } catch {
      problem = Self.readProblem
      return (header, HomeStorePage(events: [], context: [], cut: false))
    }
  }

  /// What folds a hashtag's posts, which anybody writes; nothing on a profile.
  private func spamRules() async -> SpamRules? {
    guard case .hashtag(let hashtag) = subject else { return nil }
    return await session.spamRules(hashtags: [hashtag])
  }

  /// The lists take `page`, read down from the newest post or from where the page before it ended.
  func noteRead(_ page: HomeStorePage) {
    storedBelow = page.cut ? page.events.last.map { TimelineCursor($0) } : nil
  }

  /// One tab's list, or the hashtag's, with the stored posts in its first frame.
  private func makeList(
    _ listTab: ProfileListTab, header: ProfileHeader?, page: HomeStorePage, feed: ProfileFeed, mutes rules: MuteRules
  ) -> HomeTimelineSource {
    let list: HomeTimelineSource
    switch subject {
    case .author(let author):
      list = HomeTimelineSource(
        profile: header ?? ProfileHeader(author: author, reader: session.account), tab: listTab,
        account: session.account, mutes: rules,
        mutant: mutant, host: .display(pulls: session.pullHost))
    case .hashtag(let hashtag):
      list = HomeTimelineSource(
        hashtag: hashtag, account: session.account, mutes: rules, mutant: mutant,
        host: .display(pulls: session.pullHost))
      // The newest come from the relays right after the stored ones showed: until that query ended, they are on top.
      list.opensAtNewest = true
    }
    list.links = session.links
    session.writer.petnames.follow(list, knowing: author)
    list.mutes.judge = { [weak self] in try? await feed.judge($0, spam: await self?.spamRules()) }
    list.mutes.atPull = { [session] in session.refreshMutes() }
    list.mutes.current = { [session] in session.mutes.rules }
    list.setTab(tab)
    list.profile?.actions = { [weak self] in self?.perform($0) }
    // In a task of its own: a list that leaves the screen cancels its pull, not the query.
    list.refreshAction = { [weak self] pull in await Task { await self?.pulled(until: pull) }.value }
    list.start(page.events, context: page.context, cut: false, muted: page.muted)
    list.setHoles(coverage.holes(shown: page.events.map(\.createdAt)))
    return list
  }

  /// The account's mutes changed: what shows dims now, the rest follows at the next pull (`HomeTimelineSource+Mutes`).
  func setMutes(_ rules: MuteRules) {
    for list in lists { list.setMutes(rules) }
  }

  // MARK: Actions

  private func perform(_ action: ProfileListAction) {
    switch action {
    case .expandBio(let open): for list in lists { list.setBioOpen(open) }
    case .showTab(let tab): show(tab)
    case .showPage(let page): openPage(page)
    case .loadHole(let range): loadHole(range)
    // Only Mentions has the first two: a list without a header, and its rows of what people did. Newer posts are asked
    // for by a list around a moment alone.
    case .showsNewest, .showPeople, .loadNewer: break
    case .loadOlder:
      // Until the newest posts were answered, the newest again: they alone bring newer posts. While the newest runs
      // the older posts are asked at once (the tap must not wait behind it).
      if newestAnswered || newestRunning || storedBelow != nil {
        Task { await runOlder() }
      } else {
        Task { await runNewest() }
      }
    }
  }

  /// Shows another list with the header where it is now (a restore that holds nothing), so the header and the tab
  /// tapped do not move; the list left stops applying until it shows again.
  func show(_ next: ProfileListTab) {
    guard next != tab, let leaving = shown else { return }
    let offset = leaving.rowPlacement?.rulerOffset(of: ProfileListState.headerRowID)
    leaving.stop()
    tab = next
    for list in lists { list.setTab(next) }
    guard let showing = shown else { return }
    showing.takeHeader(asIn: leaving)
    if let offset {
      showing.requestRestore(
        TimelineAnchor(rowID: ProfileListState.headerRowID, offset: offset), holdsPosition: false)
    }
    showing.resolverState.stale = true
    if visible { showing.start() }
  }

  /// What came while the screen was away goes in at once, below a header on screen too: nobody was reading, and the
  /// account's own new post is what they come to see. Not a pinned one, which would push down what they were reading.
  func appeared() {
    visible = true
    for list in lists { list.showWaitingRows() }
    shown?.start()
  }

  func disappeared() {
    visible = false
    for list in lists { list.stop() }
  }
}
