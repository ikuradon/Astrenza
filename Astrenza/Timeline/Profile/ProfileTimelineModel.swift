import Foundation
import HomeTimeline
import NostrKit
import Observation
import SyncCore

/// A profile screen's lists for one author (decision 0002, "Profiles"): `run()` builds the "Posts" and "With replies"
/// lists, fetches the newest page of the author's posts (`AccountSync.fetchAuthorPage`), shows the stored posts down to
/// where it reached, then every batch the store inserts, and returns when the task is cancelled or the sync stops.
/// The end row's tap fetches the next older page. Only the list shown applies its changes, once per display frame,
/// while the screen is on screen; the other waits, and shows with the header where it was in the list left.
@MainActor @Observable
final class ProfileTimelineModel {
  let author: PublicKey
  private(set) var tab = ProfileListTab.posts
  /// `nil` until the run built them.
  private(set) var posts: HomeTimelineSource?
  private(set) var replies: HomeTimelineSource?
  /// Set when the store could not be read: the list shows what it has, and the screen says so.
  private(set) var problem: String?
  @ObservationIgnored private let session: AccountSession
  @ObservationIgnored private var visible = false
  @ObservationIgnored private var feed: ProfileFeed?
  @ObservationIgnored private var sync: (any AccountSync)?
  /// How far down the lists may show the author's stored posts: `nil` before the first page ended.
  @ObservationIgnored private(set) var bound: ProfileBound?
  /// Where the next older page starts (its `until`), apart from the bound: the claim of the last page that answered,
  /// else, when no relay filled it, how far its relays reached (one may cap its answers without saying so); `nil` when
  /// its relays had nothing older. The bound only falls and rows shown stay, so after a newest page that came once
  /// older stored posts showed (its first try failed), or a page no relay filled that shows every stored post, the
  /// cursor sits above them and the pages it asks fill the range between as late inserts.
  @ObservationIgnored private(set) var cursor: Int64?
  /// The highest claim a page's final result brought while another page was fetched: it still holds when that one
  /// ends, since that page asked only below where it started.
  @ObservationIgnored private var raised: Int64?
  /// Batches the store inserted before the first page ended: they show once it did, within its bound.
  @ObservationIgnored private var early: [[Event]] = []
  /// The newest page ended with an answer: until then the end row's tap asks the newest page again, not an older one.
  @ObservationIgnored private(set) var newestAnswered = false
  /// A page is being fetched.
  @ObservationIgnored private(set) var fetching = false
  /// The pages fetched so far, and the final results taken. Only tests read them.
  @ObservationIgnored private(set) var pagesFetched = 0
  @ObservationIgnored private(set) var restsTaken = 0

  static let readProblem = ProfileTimelineModel.text("The profile could not read this device's store.")

  init(session: AccountSession, author: PublicKey) {
    self.session = session
    self.author = author
  }

  /// The list shown.
  var shown: HomeTimelineSource? { tab == .posts ? posts : replies }
  private var lists: [HomeTimelineSource] { [posts, replies].compactMap(\.self) }

  func run() async {
    for list in lists { list.stop() }
    (posts, replies, feed, sync, bound, early, problem) = (nil, nil, nil, nil, nil, [], nil)
    (newestAnswered, cursor) = (false, nil)
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
    } catch {
      problem = Self.readProblem
      return
    }
    let feed = ProfileFeed(store: inputs.store, author: author)
    var header = ProfileHeader(author: author)
    _ = header.ingest((try? await feed.lists()) ?? [])
    guard !Task.isCancelled else { return }
    let posts = HomeTimelineSource(profile: header, tab: .posts)
    let replies = HomeTimelineSource(profile: header, tab: .replies)
    for list in [posts, replies] {
      list.setTab(tab)
      list.profile?.actions = { [weak self] in self?.perform($0) }
    }
    (self.posts, self.replies, self.feed, self.sync) = (posts, replies, feed, inputs.sync)
    if visible { shown?.start() }
    let resolved = ProfileResolvers.connect(inputs.resolvers, to: [posts, replies])
    let mode = ProfileResolvers.follow(inputs.sync, into: [posts, replies])
    defer {
      mode.cancel()
      resolved?.end()
    }
    let first = Task { await self.fetch(until: nil) }
    let retry = Task { await self.retryNewest(after: inputs.sync) }
    defer {
      first.cancel()
      retry.cancel()
    }
    for await batch in inputs.events where !batch.isEmpty {
      guard bound != nil else {
        early.append(batch)
        continue
      }
      await show(batch)
    }
    // Its own lists only: a run started again (a new sync) may have built the next ones before this one ended.
    for list in [posts, replies] { list.stop() }
  }

  // MARK: Pages

  /// Fetches a page older than `until` (the newest when `nil`), then shows the stored posts it reached.
  private func fetch(until: Int64?) async {
    guard let sync, let feed, !fetching else { return }
    (fetching, raised) = (true, nil)
    defer { fetching = false }
    for list in lists { list.setEnd(.loading) }
    let result = await sync.fetchAuthorPage(author, until: until)
    pagesFetched += 1
    guard !Task.isCancelled, self.feed === feed else { return }
    answered(result, until: until)
    if let rest = result.rest {
      let shown = ProfileBound.reach(of: result)
      Task { [weak self] in await self?.takeRest(rest, shown: shown, from: sync, feed: feed) }
    }
    let previous = bound
    let next = ProfileBound.after(previous, result)
    do {
      let page = try await feed.posts(since: next.since, until: previous == nil ? nil : until)
      guard self.feed === feed else { return }
      for list in lists {
        if previous == nil {
          list.start(page.events, context: page.context, cut: false)
        } else {
          list.receive(page.events, context: page.context)
        }
      }
    } catch {
      problem = Self.readProblem
    }
    bound = next
    let waiting = early
    early = []
    for batch in waiting { await show(batch) }
    let end = ProfileBound.end(result, more: cursor != nil)
    for list in lists { list.setEnd(end) }
  }

  /// A page answered (asked older than `until`; the newest when `nil`): where the next one starts.
  private func answered(_ result: AuthorPages.Result, until: Int64?) {
    guard result.failure == nil else { return }
    if until == nil { newestAnswered = true }
    cursor = [ProfileBound.cursor(after: result, until: until), raised].compactMap(\.self).max()
  }

  /// The final result of a page whose requests a grace cut short ran on: its claim counts what they brought. Only when
  /// it reaches above where the page left the next one to start (`shown`, when the page ended for display), a late
  /// relay proved a range it was not asked for yet: the cursor rises there, never below what any relay that filled the
  /// page proved, so the next page asks from there and the range between arrives as late inserts. A final result that
  /// proves no more leaves the cursor where later pages took it. The bound does not move: rows shown stay. What they
  /// brought reached the lists as store batches already, within the bound.
  private func takeRest(_ fetch: Int, shown: Int64?, from sync: any AccountSync, feed: ProfileFeed) async {
    let final = await sync.authorPageRest(fetch)
    restsTaken += 1
    guard let final, self.feed === feed, let reached = ProfileBound.reach(of: final),
      shown.map({ reached > $0 }) ?? true
    else { return }
    cursor = max(cursor ?? reached, reached)
    if fetching {
      raised = max(raised ?? reached, reached)
    } else {
      for list in lists { list.setEnd(.more) }
    }
  }

  /// The newest page again when it ended without an answer and discovery then finished (no relay to ask before) or
  /// the network path came back. Changes only: the state the stream starts with may be older than the first page.
  private func retryNewest(after sync: any AccountSync) async {
    var before: (finished: Bool, online: Bool)?
    for await state in await sync.states() {
      let now = (finished: state.discovery.phase == .finished, online: state.paused != .networkPathDown)
      defer { before = now }
      guard let before, (now.finished && !before.finished) || (now.online && !before.online),
        bound != nil, !newestAnswered, !fetching
      else { continue }
      await fetch(until: nil)
    }
  }

  /// A batch the store inserted: the author's posts within the bound, and everything else (profiles, contact lists,
  /// deletions, other authors' notes a repost may show) as it is. Only the author's posts and deletions, and the notes a
  /// shown repost waits for, read context from the store: the lists take no other author's post, and the Profile tab
  /// sees every batch of the home sync. A waited note's author's stored kind 0 names its card: a stored event is not
  /// fed again. A waited note below the bound (a reposted note is often older than the repost) fills its cards as
  /// context, never as a post: the author's own note would become a row below the bound.
  private func show(_ batch: [Event]) async {
    guard let feed, let bound else { return }
    func waited(_ event: Event) -> Bool {
      event.kind == 1 && lists.contains { $0.materializer.waitsForTarget(event.id) }
    }
    let events = batch.filter { !($0.kind == 1 || $0.kind == 6) || bound.contains($0.createdAt) }
    let targets = batch.filter { $0.kind == 1 && !bound.contains($0.createdAt) && waited($0) }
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

  /// The oldest post the lists hold ("With replies" holds every post "Posts" does).
  private var oldestShown: Int64? { replies?.materializer.order.last?.createdAt }

  // MARK: Actions

  private func perform(_ action: ProfileListAction) {
    switch action {
    case .expandBio(let open): for list in lists { list.setBioOpen(open) }
    case .showTab(let tab): show(tab)
    case .loadOlder:
      // Until the newest page was answered, the newest page again; with no post shown too.
      let until = newestAnswered ? cursor ?? oldestShown : nil
      Task { await fetch(until: until) }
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

/// How far down a profile's lists show the author's stored posts (decision 0002, "Profiles": what a page claims).
enum ProfileBound: Hashable, Sendable {
  /// Down to this time (inclusive): the newest of the oldest posts of the relays that filled a page.
  case down(to: Int64)
  /// Everything stored: no relay filled the last page, so the store holds no hole a relay left.
  case all

  var since: Int64? {
    if case .down(let time) = self { return time }
    return nil
  }

  func contains(_ time: Int64) -> Bool { since.map { time >= $0 } ?? true }

  /// The bound after a page: it never rises, and a page that failed keeps it (it proved nothing, so it must not show
  /// the holes the bound hides).
  static func after(_ previous: ProfileBound?, _ result: AuthorPages.Result) -> ProfileBound {
    if result.failure != nil, let previous { return previous }
    guard let reached = result.lowerBound else { return .all }
    guard case .down(let before) = previous else { return previous == .all ? .all : .down(to: reached) }
    return .down(to: min(before, reached))
  }

  /// The next older page's `until` after a page that answered (asked older than `until`; the newest when `nil`): the
  /// page's claim, else how far its relays reached (`reach`); `nil` when it did not get below `until` (nothing older to
  /// ask for).
  static func cursor(after result: AuthorPages.Result, until: Int64?) -> Int64? {
    guard let reached = reach(of: result) else { return nil }
    return until.map { reached < $0 } ?? true ? reached : nil
  }

  /// Where a page leaves the next one to start: its claim, else how far its relays reached. A relay that sent fewer
  /// events than it asked claims nothing, but may have cut its answer short: the next page starts above its oldest
  /// post, not below the stored posts the list shows.
  static func reach(of result: AuthorPages.Result) -> Int64? { result.lowerBound ?? result.reached }

  /// The end row after a page: its failure, else whether there is an older page to ask (`more`: a cursor).
  static func end(_ result: AuthorPages.Result, more: Bool) -> ProfileEnd {
    switch result.failure {
    case .noRelay: return .failed(String(localized: "No relay to ask"))
    case .noAnswer: return .failed(String(localized: "No relay answered"))
    case .noConnection: return .failed(String(localized: "No connection"))
    case nil: return more ? .more : .exhausted
    }
  }
}
