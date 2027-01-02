import AstrenzaCore
import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import SyncCore
import TimelineSources

// MARK: What the list grows by
extension PostsAroundModel {
  /// How long a relay may take while there is nothing to look at.
  private static let opening = Interval.seconds(5)
  /// The stretches one load of newer posts goes through at most without finding any.
  private static let newerSteps = 8

  /// A batch the store inserted: their posts of the time the list shows, whatever is no post (profiles, deletions), and
  /// the posts its cards wait for.
  func take(_ batch: [Event], from feed: ProfileFeed) async {
    guard let list = source, self.feed === feed else { return }
    let (newest, oldest) = (list.materializer.newestRead?.createdAt, list.materializer.oldestRead?.createdAt)
    func shows(_ time: Int64) -> Bool {
      guard stretch.holds(time), let newest, let oldest else { return false }
      // What the store has beyond those read comes with its page, or posts between them and this one would be missing.
      return (!hasStored.above || time <= newest) && (!hasStored.below || time >= oldest)
    }
    func isPost(_ event: Event) -> Bool { event.kind == 1 || event.kind == 6 }
    let events = batch.filter { !isPost($0) || (subject.holds($0) && shows($0.createdAt)) }
    let listed = Set(events.map(\.id))
    let targets = batch.filter { !listed.contains($0.id) && list.materializer.waitsForCard($0) }
    guard !events.isEmpty || !targets.isEmpty else { return }
    let shown = events.filter { isPost($0) || ($0.kind == 5 && subject.holds($0)) } + targets
    let judged = shown.isEmpty ? nil : try? await feed.judged(shown)
    guard source === list else { return }
    list.receive(events, context: targets + (judged?.context ?? []), muted: judged?.muted)
  }

  func perform(_ action: ProfileListAction) {
    switch action {
    case .loadOlder:
      // Of an empty list the end row says why it is: everything is looked for again.
      failure.older = nil
      if hasPost { Task { await loadOlder() } } else { Task { await openAgain() } }
    case .loadNewer: loadNewer()
    // Of a header, of Mentions, and of the coverage, which the list has none of.
    case .expandBio, .showTab, .showPage, .showPeople, .loadHole, .showsNewest: break
    }
  }

  private func openAgain() async {
    failure = (nil, nil)
    await open()
  }

  // MARK: The relays

  /// Where the relays covered them already, for whatever list.
  func takeCovered(_ sync: any AccountSync) async {
    stretch.take(covered: await sync.queryCoverage(subject.spec(), leavingOut: []))
  }

  /// Asks for the next older posts; whether the stretch grew.
  func askOlder() async -> Bool {
    guard let feed, let question = stretch.older, let answer = await ask(question), self.feed === feed else {
      return false
    }
    failure.older = answer.failure
    guard answer.failure == nil else { return false }
    stretch.olderAnswered(cut: answer.cut)
    return true
  }

  /// Asks for the next stretch of newer posts until it is whole; whether it is.
  func askNewer(atLeast target: Int64? = nil, for pull: PullRound? = nil) async -> Bool {
    guard let feed else { return false }
    failure.newer = nil
    while let question = stretch.newer(now: now(), atLeast: target) {
      guard let answer = await ask(question, for: pull), self.feed === feed else { return false }
      failure.newer = answer.failure
      guard answer.failure == nil else { return false }
      if stretch.newerAnswered(cut: answer.cut, now: now()) { return true }
    }
    // It reaches now already.
    pull?.hear(.answered)
    return false
  }

  /// A question for what somebody wrote then. It claims nothing (`MomentStretch`). `nil`: it was cut off.
  private func ask(
    _ range: ClosedRange<Int64>, for pull: PullRound? = nil
  ) async -> (cut: Int64?, failure: String?)? {
    guard let sync = inputs?.sync else { return nil }
    var spec = subject.spec(since: range.lowerBound, until: range.upperBound)
    spec.recordsCoverage = false
    if !hasPost { spec.timeLimit = Self.opening }
    let answer = await pulls.answer(to: spec, on: sync, until: pull)
    guard let end = answer.end, !Task.isCancelled else { return nil }
    // A relay that has more answered, however much is left.
    if let failure = ProfileCoverage.failure(end, grew: answer.isAnswered || answer.rest != nil) {
      return (nil, failure)
    }
    // Nothing is known of the time when a relay got no further than its first second, or the app was left meanwhile.
    let isOpen = answer.rest.map { $0 >= range.upperBound } ?? false
    return isOpen || end.isPaused ? (nil, TimelineEnd.partlyReason) : (answer.rest, nil)
  }

  // MARK: Growing

  /// The next older posts: what the store has of them, else what the relays say.
  func loadOlder() async {
    guard !loadsOlder, let feed, let sync = inputs?.sync, let oldest = source?.materializer.oldestRead else { return }
    loadsOlder = true
    settle()
    if !hasStored.below, await askOlder() {
      // Not as the batches have them, one by one.
      hasStored.below = true
      await takeCovered(sync)
    }
    if hasStored.below {
      let below = TimelineCursor(createdAt: oldest.createdAt, id: oldest.id)
      let page = await receive(from: feed) { [from = stretch.from] in try await feed.posts(since: from, below: below) }
      if let page { hasStored.below = page.cut } else { failure.older = ProfileTimelineModel.readProblem }
    }
    guard self.feed === feed else { return }
    loadsOlder = false
    settle()
  }

  /// The next newer posts, unless they are on their way.
  @discardableResult
  func loadNewer(for pull: PullRound? = nil) -> Task<Void, Never> {
    if let newerLoad { return newerLoad }
    let load = Task { await growUp(for: pull) }
    newerLoad = load
    settle()
    return load
  }

  /// They show once nothing is missing between them and the first post. Who was silent for long has nothing in the next
  /// stretch, so it goes on until something comes.
  private func growUp(for pull: PullRound?) async {
    guard let feed, let sync = inputs?.sync else { return }
    for _ in 0..<Self.newerSteps {
      guard self.feed === feed, let newest = source?.materializer.newestRead else { break }
      if hasStored.above {
        pull?.hear(.answered)
      } else {
        guard await askNewer(for: pull) else { break }
        hasStored.above = true
        await takeCovered(sync)
      }
      let above = TimelineCursor(createdAt: newest.createdAt, id: newest.id)
      let until = stretch.reachesNow ? nil : stretch.through
      let page = await receive(from: feed) { try await feed.posts(above: above, until: until) }
      guard let page else {
        failure.newer = ProfileTimelineModel.readProblem
        break
      }
      hasStored.above = page.cut
      stretch.brought(page.events.count)
      if !page.events.isEmpty { break }
    }
    guard self.feed === feed else { return }
    newerLoad = nil
    settle()
  }

  /// A stored page goes into the list. `nil`: it could not be read, or the list is another one.
  private func receive(
    from feed: ProfileFeed, _ read: () async throws -> HomeStorePage
  ) async -> HomeStorePage? {
    let list = source
    do {
      let page = try await read()
      guard self.feed === feed, let list, source === list else { return nil }
      list.receive(page.events, context: page.context, muted: page.muted)
      return page
    } catch {
      problem = ProfileTimelineModel.readProblem
      return nil
    }
  }

  /// A pull asks for the newer posts that come next, like a scroll to the top, and again for what failed there.
  func pulled(until pull: PullRound) async {
    Task {
      if hasPost {
        // One on its way says nothing of the pull: it is asked for anew.
        await newerLoad?.value
        await loadNewer(for: pull).value
      } else {
        await openAgain()
      }
      pull.hear(.ended)
    }
    await pull.over()
  }

  /// What the end row says, and whether the newer posts go on loading by themselves: after a failure a pull goes on.
  func settle() {
    let end: TimelineEnd =
      if loadsOlder {
        .loading
      } else if let why = failure.older ?? (hasPost ? nil : failure.newer) {
        .failed(why)
      } else {
        hasStored.below || stretch.older != nil ? .more : .exhausted
      }
    source?.setEnd(end)
    let isLeft = failure.newer == nil && (hasStored.above || !stretch.reachesNow)
    source?.setNewer(newerLoad != nil ? .loading : isLeft ? .more : .none)
  }
}
