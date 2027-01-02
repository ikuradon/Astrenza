import Foundation
import HomeTimeline
import NostrKit
import Observation
import RelayCore
import StoreCore
import Sync
import SyncCore
import TimelineSources

/// What somebody wrote around a moment (docs/spec.md, "Posts around a moment"), on a screen pushed over the list that
/// led there: the post nearest to it at the top edge, newer ones above and older ones below, more of both as the reader
/// comes near.
///
/// What it knows to be whole is its own (`MomentStretch`): the relays covered a part of it already where the account
/// follows somebody or saw their profile, and the rest is asked for here without a claim to it, so the profile, Home and
/// its gaps are as they were. What the questions bring is read from the store, like every list.
@MainActor @Observable
final class PostsAroundModel {
  let author: PublicKey
  let moment: Int64
  /// What the row called them that led here.
  let name: String
  /// `nil` until a post is known to be the nearest, or nobody can say more.
  private(set) var source: HomeTimelineSource?
  /// Set when the store could not be read.
  var problem: String?
  @ObservationIgnored let session: AccountSession
  @ObservationIgnored let pulls: ListPulls
  @ObservationIgnored private var visible = false
  @ObservationIgnored var inputs: ProfileTimelineInputs?
  @ObservationIgnored var feed: ProfileFeed?
  /// The mutes `feed` began with.
  @ObservationIgnored private var rules = MuteRules.none
  @ObservationIgnored private var resolvers: ResolversFeed?
  @ObservationIgnored private var network: SyncState?
  @ObservationIgnored var stretch: MomentStretch
  /// The store holds more of the stretch than the list read: below its last post, and above its first one.
  @ObservationIgnored var hasStored = (below: false, above: false)
  /// Why the last question about older posts failed, and about newer ones.
  @ObservationIgnored var failure: (older: String?, newer: String?)
  /// The list is looked for, and what the store inserted since its first posts were read.
  @ObservationIgnored private(set) var isOpening = false
  @ObservationIgnored private var early: [[Event]]?
  @ObservationIgnored var loadsOlder = false
  @ObservationIgnored var newerLoad: Task<Void, Never>?
  /// The second it is now; the tests have their own.
  @ObservationIgnored var now: @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970) }

  /// The questions a look for the nearest post takes on each side at most: somebody can have been silent for years.
  private static let openingSteps = 6

  init(session: AccountSession, postsOf author: PublicKey, named name: String, around moment: Int64) {
    (self.session, self.author, self.name, self.moment) = (session, author, name, moment)
    stretch = MomentStretch(around: moment)
    pulls = ListPulls(session.pullHost)
  }

  var subject: PostListSubject { .author(author) }

  func run() async {
    source?.stop()
    (source, problem, inputs, feed, resolvers, network) = (nil, nil, nil, nil, nil, nil)
    (stretch, hasStored, failure) = (MomentStretch(around: moment), (false, false), (nil, nil))
    (isOpening, early, loadsOlder, newerLoad) = (false, nil, false, nil)
    guard let inputs = await readInputs(), !Task.isCancelled else { return }
    rules = session.mutes.rules
    let feed = ProfileFeed(store: inputs.store, subject: subject, mutes: rules)
    let resolvers = ProfileResolvers.connect(inputs.resolvers) { [weak self] in [self?.source].compactMap(\.self) }
    (self.inputs, self.feed, self.resolvers) = (inputs, feed, resolvers)
    let states = Task { await self.follow(inputs.sync) }
    let opening = Task { await self.open() }
    defer {
      states.cancel()
      opening.cancel()
      resolvers?.end()
    }
    for await batch in inputs.events where !batch.isEmpty {
      if early == nil { await take(batch, from: feed) } else { early?.append(batch) }
    }
    if self.feed === feed { source?.stop() }
  }

  /// `nil` when the session ended, or its store cannot be read.
  private func readInputs() async -> ProfileTimelineInputs? {
    do {
      return try await session.profileInputs()
    } catch {
      problem = ProfileTimelineModel.readProblem
      return nil
    }
  }

  /// Mobile data mode reaches the list, and what failed is tried again once the network is back.
  private func follow(_ sync: any AccountSync) async {
    for await state in await sync.states() {
      let before = network
      network = state
      if before?.resolveNetwork != state.resolveNetwork {
        source?.setMobileData(state.mobileData, picturesWait: state.picturesWait)
      }
      guard before?.paused == .networkPathDown, state.paused != .networkPathDown else { continue }
      failure = (nil, nil)
      if hasPost { settle() } else { Task { await open() } }
    }
  }

  // MARK: The first posts

  var hasPost: Bool { source?.materializer.newestRead != nil }

  /// Looks for the post nearest to the moment until what is known around it says which one that is, or nobody can say
  /// more, and shows the list with it.
  func open() async {
    guard !isOpening, let sync = inputs?.sync, let feed else { return }
    isOpening = true
    defer { if self.feed === feed { isOpening = false } }
    if !hasPost, source != nil { source?.setEnd(.loading) }
    await findRelays(sync, feed)
    await takeCovered(sync)
    var steps = 0
    while self.feed === feed, !Task.isCancelled {
      // What comes from here on may be in neither the read nor the list.
      early = []
      let read = await firstPosts(feed)
      guard self.feed === feed, !Task.isCancelled else { return }
      let distance = read.page.events.map { abs($0.createdAt - moment) }.min()
      // Nobody is asked again at once who could not say.
      let goesDown = failure.older == nil && stretch.mayMissOlder(within: distance)
      let goesUp = failure.newer == nil && stretch.mayMissNewer(within: distance)
      guard goesDown || goesUp, steps < Self.openingSteps else { return show(read, from: feed) }
      steps += 1
      async let older = goesDown ? askOlder() : false
      async let newer = goesUp ? askNewer(atLeast: distance.map { moment + $0 }) : false
      _ = await (older, newer)
    }
  }

  /// Somebody the account does not follow may be met here for the first time: until it is known where they write, only
  /// the account's own relays would be asked.
  private func findRelays(_ sync: any AccountSync, _ feed: ProfileFeed) async {
    let stored = (try? await feed.lists()) ?? []
    guard QueryPlanner.writeRelays(of: author, lists: stored).isEmpty else { return }
    _ = await sync.lookUpProfiles([author], for: .opened)
  }

  private func firstPosts(_ feed: ProfileFeed) async -> (page: HomeStorePage, isCutAbove: Bool) {
    let none = (page: HomeStorePage(events: [], context: [], cut: false), isCutAbove: false)
    guard let known = stretch.known else { return none }
    do {
      return try await feed.posts(around: moment, within: known)
    } catch {
      problem = ProfileTimelineModel.readProblem
      return none
    }
  }

  private func show(_ read: (page: HomeStorePage, isCutAbove: Bool), from feed: ProfileFeed) {
    let list = makeList(feed)
    list.start(read.page.events, context: read.page.context, cut: false, muted: read.page.muted)
    list.open(at: moment)
    source?.stop()
    (source, hasStored) = (list, (read.page.cut, read.isCutAbove))
    settle()
    if visible { list.start() }
    // They may have changed meanwhile.
    if session.mutes.rules.version > rules.version { setMutes(session.mutes.rules) }
    let missed = early ?? []
    early = nil
    if !missed.isEmpty { Task { for batch in missed { await take(batch, from: feed) } } }
  }

  private func makeList(_ feed: ProfileFeed) -> HomeTimelineSource {
    let list = HomeTimelineSource(
      postsOf: author, account: session.account, mutes: rules, host: .display(pulls: session.pullHost))
    list.links = session.links
    list.resolverFeed = resolvers
    if let network { list.setMobileData(network.mobileData, picturesWait: network.picturesWait) }
    session.writer.petnames.follow(list)
    list.mutes.judge = { try? await feed.judge($0) }
    list.mutes.atPull = { [session] in session.refreshMutes() }
    list.mutes.current = { [session] in session.mutes.rules }
    list.profile?.actions = { [weak self] in self?.perform($0) }
    // In a task of its own: a list that leaves the screen cancels its pull, not the question.
    list.refreshAction = { [weak self] pull in await Task { await self?.pulled(until: pull) }.value }
    return list
  }

  func setMutes(_ rules: MuteRules) { source?.setMutes(rules) }

  /// What came while the screen was away goes in at once: nobody was reading.
  func appeared() {
    visible = true
    source?.showWaitingRows()
    source?.start()
  }

  func disappeared() {
    visible = false
    source?.stop()
  }
}
