import Foundation
import HomeTimeline
import NostrKit
import ResolverCore
import SyncCore
import TimelineRows

/// Where the home timeline sends the resolvers' inputs (decision 0002, "Resolvers"): the app's `Resolvers`, or a
/// workload's scripted resolvers.
@MainActor
public protocol HomeResolverFeed: AnyObject {
  func send(_ input: ResolveScheduler.Input)
  /// A window, with the hints of its cards' notes (`HomeTimelineSource.noteHints`) for the lookups it starts.
  func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints])
  /// As above, with the pictures of the window's rows whose size or blurhash nobody said yet, the visible rows' first:
  /// the user's preview server may know, where there is one.
  func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints], unknownPictures: [String])
}

extension HomeResolverFeed {
  public func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints], unknownPictures: [String]) {
    send(input, noteHints: noteHints)
  }
}

/// What the timeline told the resolvers last, so it tells them only what changed.
public struct HomeResolverState {
  var network = ResolveNetwork(mobileData: false)
  var moving = false
  var window: TimelineResolveWindow?
  /// Rows of the window changed (inserted, resolved) since the window was sent, or the list stopped: send it again.
  public var stale = true
  /// The jobs the window's rows want, less what was delivered to rows that stayed in it.
  var requests = HomeResolveWindow()
  /// Posts a picture result reached in this tick (the `pictureGrowsRow` mutant grows them).
  var pictureResolved: Set<EventID> = []
}

// MARK: Resolvers
extension HomeTimelineSource {
  /// What resolvers brought (`Resolvers.results()`); it applies in the next tick, with the other changes, as a
  /// resolve of the posts it reaches: content only, except a link card's change of layout, a declared height change.
  public func receive(resolved results: [ResolveResult]) {
    resolverState.requests.received(results)
    links?.record(results)
    lookupsEnded(results)
    if hasHeader { applyHeader(results) }
    var update = HomeUpdate()
    update.resolved = materializer.apply(results)
    if mutant == .pictureGrowsRow, results.contains(where: { if case .image = $0 { true } else { false } }) {
      resolverState.pictureResolved.formUnion(update.resolved)
    }
    if !update.isEmpty { pending.append(update) }
  }

  /// What the account's other lists learned before this one was made.
  func start(with known: [ResolveResult]) {
    _ = materializer.apply(known)
    if hasHeader { applyHeader(known) }
  }

  /// Mobile data mode without a preview server: pictures wait for a tap in it.
  public func setMobileData(_ on: Bool) { setMobileData(on, picturesWait: on) }

  /// Mobile data mode changed (R7), or whether pictures wait for a tap: the resolvers hold link pages back, take
  /// waiting pictures from the cache only, and the rows offer their loads. Kept for a feed attached later, which hears
  /// it before the first window: a window the resolvers took for one off mobile data would download its pictures and
  /// read its pages. The window goes again at the next rest: the jobs that ended refused left the resolvers' window,
  /// and the change lets them start.
  public func setMobileData(_ on: Bool, picturesWait: Bool) {
    let network = ResolveNetwork(mobileData: on, picturesWait: picturesWait)
    links?.isOnMobileData = on
    if network != resolverState.network { resolverState.stale = true }
    resolverState.network = network
    resolverFeed?.send(.network(network))
  }

  /// A row's tap: a load button's job starts on this list's resolvers (R7), as a tap, so it downloads in mobile data
  /// mode. A reveal of a content warning or of a collapsed muted post changes its row in the next tick, as a resolve: its change of layout is declared
  /// and, should a momentum begin before it applies, held like every growth.
  public func perform(_ action: TimelineRowAction) {
    switch action {
    case .load(let job): resolverFeed?.send(.tapped(job))
    case .revealPost(let id): resolved(materializer.revealPost(of: id))
    case .revealQuote(let id): resolved(materializer.revealQuote(of: id))
    case .hide(let note, let row): hide(note, in: row)
    case .expandBio, .showTab, .showPage, .showPeople: performProfile(action)
    case .conversation: break
    }
  }

  /// Once per tick, after the batch: the list's motion, and the rows' jobs when the window or its rows changed (the
  /// rows on screen first, then those near it). Which rows those are while the list moves, the list says
  /// (`TimelineGrowthHold.resolveWindow()`); which of their jobs start then, the scheduler.
  func feedResolvers(changed batch: TimelineApplyBatch?) {
    guard let feed = resolverFeed else { return }
    if let batch, !batch.insertedIDs.isEmpty || !batch.updatedIDs.isEmpty || !batch.removedIDs.isEmpty {
      resolverState.stale = true
    }
    let state = growthHold?.scrollState ?? .atRest
    let moving = mutant == .resolvesWhileMoving ? false : state.tracking || state.decelerating
    if moving != resolverState.moving {
      resolverState.moving = moving
      resolverState.stale = true
      feed.send(.moving(moving))
    }
    guard let window = growthHold?.resolveWindow() else { return }
    guard resolverState.stale || window != resolverState.window else { return }
    resolverState.window = window
    resolverState.stale = false
    let (shown, near) = (window.visible.compactMap(post), window.ahead.compactMap(post))
    let jobs = resolverState.requests.jobs(
      visible: shown, ahead: near, ready: pictureReady, loadable: Self.isLoadable)
    let header = headerJobs(in: window)
    let waiting = waitingReposts(near: window)
    // A profile asks for its person's own when it opens.
    let again = links?.jobsToAskAgain(for: shown, but: profile?.row?.header.author) ?? []
    let input = ResolveScheduler.Input.window(
      visible: header.visible + jobs.visible + again,
      ahead: header.ahead + jobs.ahead + waiting.map { .note($0.target) })
    let hints = Self.noteHints(of: shown + near)
    feed.send(
      input,
      noteHints: waiting.reduce(into: hints) { $0[$1.target] = $0[$1.target]?.merged(with: $1.hints) ?? $1.hints },
      unknownPictures: HomeResolveWindow.unknownPictures(of: shown + near, in: jobs))
  }

  /// Where the notes of the cards and the reply lines without one may be found (decision 0002, "Resolvers", by-id
  /// reads): each one's hints (a repost's target's too), merged across the rows that reference the same note, in the rows'
  /// order. The lookup jobs are keyed by the post's name only, so the hints go beside them.
  nonisolated static func noteHints(of posts: [HomePost]) -> [PostName: NoteHints] {
    var hints: [PostName: NoteHints] = [:]
    for post in posts {
      let shown = post.repostedPost
      for card in [post.answered?.card, post.card, shown?.answered?.card, shown?.card].compactMap(\.self)
      where card.note == nil {
        hints[card.name] = hints[card.name].map { $0.merged(with: card.hints) } ?? card.hints
      }
    }
    return hints
  }

  // MARK: Growth

  /// A row's layout (`HomeRowLayout`): what of its post sizes it beyond what it was first shown with.
  public nonisolated static func layout(of post: HomePost) -> HomeRowLayout { post.rowLayout(loadable: isLoadable) }

  /// Whether applying post `id` now changes its row's height: the layout its row shows differs from the post's.
  func changesHeight(_ id: EventID) -> Bool {
    layouts(id).map { $0.shown != $0.post } ?? false
  }

  /// The layout row `id` shows and the one its post has now, as the row draws it (`asDrawn`); `nil` when it shows no post
  /// or the post is gone.
  private func layouts(_ id: EventID) -> (shown: HomeRowLayout, post: HomeRowLayout)? {
    let row = Self.rowID(id)
    guard case .post(let shown) = modelsByID[row]?.content, let post = materializer.post(id) else { return nil }
    return (Self.layout(of: shown), Self.layout(of: asDrawn(post, over: shown, in: row)))
  }

  /// When a resolve of post `id` that changes its row's height waits: during a momentum, latched until it ends, and
  /// during a pull and while the band of a refresh closes (decision 0002, "Hold"). Another drag does not hold it: the
  /// change applies compensated, as every other height change does while the list is dragged.
  func growthWaits(_ id: EventID) -> Bool {
    guard let hold = growthHold else { return false }
    switch mutant {
    case .linkGrowthIgnoresHold: return false
    case .mediaGrowthIgnoresHold where layouts(id).map({ $0.shown.media != $0.post.media }) ?? false: return false
    case .repostGrowthIgnoresHold where layouts(id).map({ $0.shown.repost != $0.post.repost }) ?? false: return false
    case .quoteGrowthIgnoresHold where layouts(id).map({ $0.shown.quotes != $0.post.quotes }) ?? false: return false
    default: return hold.holds(Self.rowID(id))
    }
  }

  /// Every released growth's row is measured in the release batch, whatever its post got while it was held: a later
  /// resolve can bring the layout back to the one the row shows (a repost's target that arrived, then was deleted),
  /// and a deletion can remove the post (its row, still shown while the removal waits under R11, keeps what it showed),
  /// so the layouts alone do not say the row is unchanged; a net-zero change is measured too. A row this batch removes
  /// has nothing to measure, and a change a growth mutant left undeclared stays so.
  func measureReleased(_ id: EventID, _ builder: inout HomeBatchBuilder) {
    let rowID = Self.rowID(id)
    guard modelsByID[rowID] != nil, !builder.removed.contains(rowID), !builder.undeclared.contains(rowID) else {
      return
    }
    builder.updated.insert(rowID)
    builder.heightChanges.updateValue(nil, forKey: rowID)
  }

  /// Moves this tick's resolves that change their row's height while growth waits to the held list, each post once,
  /// and keeps every later resolve of a held post with it, whether or not it changes the layout the row shows: its row
  /// keeps what it shows until the release, which applies the post as it then is in one batch. Asking only whether
  /// the layout changes would let through a resolve that brings it back to the shown one (a held target deleted
  /// before the release), which changes what the row draws during the momentum. What does not wait for a momentum may
  /// still wait for the reader of its own row (`queueQuote`).
  func holdGrowth(_ work: inout HomeTickWork, now: Double) {
    for id in work.resolved.sorted() {
      let held = changes.held.contains { $0.work.growth == id }
      if held, mutant != .heldGrowthShowsLaterResolve {
        work.resolved.remove(id)
        continue
      }
      guard changesHeight(id) else { continue }
      guard growthWaits(id) else {
        queueQuote(of: id, now: now)
        continue
      }
      work.resolved.remove(id)
      if !held { changes.hold(.growth(of: id), time: now) }
    }
  }

  func beginTick() {
    followWarnings()
    changes.beginTick()
  }

  /// Posts that come from now on show what their content warning covers, or its cover: the choice may have changed.
  func followWarnings() {
    let opens = host.opensWarnings()
    if materializer.opensWarnings != opens { materializer.opensWarnings = opens }
  }

  /// HTTPS and a public host as written: what the public loader may ask for (`PublicURL.loadable`).
  public nonisolated static func isLoadable(_ url: String) -> Bool {
    URL(string: url).flatMap(PublicURL.loadable) != nil
  }
}
