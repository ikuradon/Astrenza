import Foundation
import HomeTimeline
import NostrKit
import Observation
import RelayCore
import SyncCore
import TimelineSources
import TimelineSpikeKit

/// A profile screen's lists for one author (decision 0002, "Profiles"): `run()` builds the "Posts" and "With replies"
/// lists from the author's stored posts down to what coverage proves (`ProfileCoverage`), with the gap rows of the
/// coverage's holes, then runs the author's newest posts and lists queries, shows every batch the store inserts above
/// the shown floor, and returns when the task is cancelled or the sync stops. After each query's end the coverage is
/// read again: the floor only falls, and the posts it newly proves append; new gap rows apply as late inserts. The end
/// row's tap asks the next older posts, a gap row's tap its range. Only the list shown applies its changes, once per
/// display frame, while the screen is on screen; the other waits, and shows with the header where it was in the list
/// left.
@MainActor @Observable
final class ProfileTimelineModel {
  let author: PublicKey
  private(set) var tab = ProfileListTab.posts
  /// `nil` until the run built them.
  private(set) var posts: HomeTimelineSource?
  private(set) var replies: HomeTimelineSource?
  /// Set when the store could not be read: the list shows what it has, and the screen says so.
  var problem: String?
  @ObservationIgnored private let session: AccountSession
  @ObservationIgnored private let mutant: HomeTimelineMutant?
  @ObservationIgnored private var visible = false
  @ObservationIgnored var feed: ProfileFeed?
  @ObservationIgnored var sync: (any AccountSync)?
  /// The shown floor, the coverage last read and the gap rows (`ProfileCoverage`).
  @ObservationIgnored var coverage: ProfileCoverage
  /// The newest posts query ended with an answer: until then the end row's tap asks the newest again, not older posts.
  @ObservationIgnored var newestAnswered = false
  /// The newest posts query runs; one asked again while it runs (the author's relays changed) runs after it.
  @ObservationIgnored var newestRunning = false
  @ObservationIgnored var newestAgain = false
  /// An older posts query (the end row's tap) runs, up to this second: the stored posts it brings show as they arrive.
  @ObservationIgnored var olderRunning = false
  @ObservationIgnored var olderUntil: Int64?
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

  static let readProblem = ProfileTimelineModel.text("The profile could not read this device's store.")

  init(session: AccountSession, author: PublicKey, mutant: HomeTimelineMutant? = nil) {
    self.session = session
    self.author = author
    self.mutant = mutant
    coverage = ProfileCoverage(mutant: mutant)
  }

  /// The list shown.
  var shown: HomeTimelineSource? { tab == .posts ? posts : replies }
  var lists: [HomeTimelineSource] { [posts, replies].compactMap(\.self) }

  /// The author's posts with their deletions (decision 0002, "Profiles"), from `since` up to `until` (the newest when
  /// `nil`): the query whose coverage decides what the lists show.
  static func postsSpec(_ author: PublicKey, since: Int64 = ProfileCoverage.queryFloor, until: Int64? = nil)
    -> QuerySpec
  {
    QuerySpec(authors: [author], kinds: [1, 5, 6], until: until, since: since)
  }

  /// The header's profile and follow count and the author's relay list: one page, no coverage (a lookup).
  static func listsSpec(_ author: PublicKey) -> QuerySpec {
    QuerySpec(authors: [author], kinds: [0, 3, RelayLists.relayListKind], pages: 1, recordsCoverage: false)
  }

  func run() async {
    for list in lists { list.stop() }
    (posts, replies, feed, sync, problem, refreshing) = (nil, nil, nil, nil, nil, nil)
    (coverage, newestAnswered, newestRunning, newestAgain) = (ProfileCoverage(mutant: mutant), false, false, false)
    (olderRunning, olderUntil, complete, failure, writeRelays) = (false, nil, false, nil, [])
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
    } catch {
      problem = Self.readProblem
      return
    }
    let feed = ProfileFeed(store: inputs.store, author: author)
    let (header, page) = await readStored(feed, sync: inputs.sync)
    guard !Task.isCancelled else { return }
    let posts = makeList(.posts, header: header, page: page)
    let replies = makeList(.replies, header: header, page: page)
    (self.posts, self.replies, self.feed, self.sync) = (posts, replies, feed, inputs.sync)
    // The first frame shows the end row loading while the newest query runs (and fills an empty list).
    let began = beginNewest()
    updateEnd()
    if visible { shown?.start() }
    let resolved = ProfileResolvers.connect(inputs.resolvers, to: [posts, replies])
    let mode = ProfileResolvers.follow(inputs.sync, into: [posts, replies])
    defer {
      mode.cancel()
      resolved?.end()
    }
    let newest = Task { if began { await self.finishNewest() } }
    let lookup = Task { await self.runLists() }
    let retry = Task { await self.retryNewest(after: inputs.sync) }
    defer {
      newest.cancel()
      lookup.cancel()
      retry.cancel()
    }
    for await batch in inputs.events where !batch.isEmpty { await show(batch) }
    // Its own lists only: a run started again (a new sync) may have built the next ones before this one ended.
    for list in [posts, replies] { list.stop() }
  }

  /// A batch the store inserted: the author's posts the coverage shows (`ProfileCoverage.shows`) or an older query
  /// running asks, and everything else (profiles, contact lists, deletions, other authors' notes a card may show) as
  /// it is. Only the author's posts and deletions, and the notes a shown card (a quote's, a repost's) waits for, read
  /// context from the store: the lists take no other author's post, and the Profile tab sees every batch of the home
  /// sync. A waited note's author's stored kind 0 names its card: a stored event is not fed again. A waited note below
  /// the floor (a quoted or reposted note is often older than the post) fills its cards as context, never as a post:
  /// the author's own note would become a row below the floor.
  private func show(_ batch: [Event]) async {
    guard let feed else { return }
    let (coverage, olderUntil) = (coverage, olderUntil)
    func shows(_ time: Int64) -> Bool { coverage.shows(time) || olderUntil.map { time <= $0 } == true }
    func waited(_ event: Event) -> Bool { lists.contains { $0.materializer.waitsForCard(event.id) } }
    let events = batch.filter { !($0.kind == 1 || $0.kind == 6) || shows($0.createdAt) }
    let targets = batch.filter { ($0.kind == 1 || $0.kind == 6) && !shows($0.createdAt) && waited($0) }
    guard !events.isEmpty || !targets.isEmpty else { return }
    let read =
      events.filter { event in (event.pubkey == author && [1, 5, 6].contains(event.kind)) || waited(event) } + targets
    var context: [Event] = []
    if !read.isEmpty {
      do {
        context = try await feed.context(for: read)
      } catch {
        problem = Self.readProblem
      }
    }
    guard self.feed === feed else { return }
    for list in lists { list.receive(events, context: targets + context) }
  }

  /// What the lists start with: the header from the stored lists, and the stored posts down to the shown floor.
  private func readStored(_ feed: ProfileFeed, sync: any AccountSync) async -> (ProfileHeader, HomeStorePage) {
    var header = ProfileHeader(author: author)
    let stored = (try? await feed.lists()) ?? []
    _ = header.ingest(stored)
    writeRelays = QueryPlanner.writeRelays(of: author, lists: stored)
    _ = coverage.take(await sync.queryCoverage(Self.postsSpec(author)))
    do {
      return (header, try await feed.posts(since: coverage.shownFrom, until: nil))
    } catch {
      problem = Self.readProblem
      return (header, HomeStorePage(events: [], context: [], cut: false))
    }
  }

  /// One tab's list: its first frame shows the stored posts and the gap rows known now together.
  private func makeList(_ listTab: ProfileListTab, header: ProfileHeader, page: HomeStorePage) -> HomeTimelineSource {
    let list = HomeTimelineSource(profile: header, tab: listTab, mutant: mutant, host: .display())
    list.links = session.links
    list.setTab(tab)
    list.profile?.actions = { [weak self] in self?.perform($0) }
    list.gapLoadRequested = { [weak self] id, range, _ in self?.loadGap(id, range) }
    list.start(page.events, context: page.context, cut: false)
    list.showGaps(coverage.gaps(shown: page.events.filter { $0.kind == 1 || $0.kind == 6 }.map(\.createdAt)))
    return list
  }

  // MARK: Actions

  private func perform(_ action: ProfileListAction) {
    switch action {
    case .expandBio(let open): for list in lists { list.setBioOpen(open) }
    case .showTab(let tab): show(tab)
    case .loadOlder:
      // Until the newest posts were answered, the newest again: they alone bring newer posts. While the newest runs
      // the older posts are asked at once (the tap must not wait behind it).
      if newestAnswered || newestRunning {
        Task { await runOlder() }
      } else {
        Task { await runNewest() }
      }
    }
  }

  /// Shows the other list with the header where it is now (a restore that holds nothing), so the header and the tab
  /// tapped do not move; the list left stops applying until it shows again.
  func show(_ next: ProfileListTab) {
    guard next != tab, let leaving = shown else { return }
    let offset = leaving.rowPlacement?.rulerOffset(of: ProfileListState.headerRowID)
    leaving.stop()
    tab = next
    for list in lists { list.setTab(next) }
    guard let showing = shown else { return }
    if let offset {
      showing.requestRestore(
        TimelineAnchor(rowID: ProfileListState.headerRowID, offset: offset), holdsPosition: false)
    }
    showing.resolverState.stale = true
    if visible { showing.start() }
  }

  func appeared() {
    visible = true
    shown?.start()
  }

  func disappeared() {
    visible = false
    for list in lists { list.stop() }
  }

  private static func text(_ key: String.LocalizationValue) -> String { String(localized: key) }
}
