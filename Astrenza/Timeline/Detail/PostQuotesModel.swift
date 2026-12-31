import Foundation
import HomeTimeline
import NostrKit
import Observation
import RelayCore
import ResolverCore
import StoreCore
import Sync
import SyncCore
import TimelineSources

/// The posts that quote a post (docs/spec.md, "The quotes of a post"), on a screen pushed over the list or the detail
/// that asked for them: the stored ones, then what relays have. Everything they bring is listed from the store.
@MainActor @Observable
final class PostQuotesModel {
  let post: EventID
  let source: PostQuotesSource
  /// What the row under the quotes says.
  private(set) var end = TimelineEnd.loading
  private(set) var problem: String?
  /// The pulls, and what the last one came to.
  let pulls: ListPulls
  @ObservationIgnored private let session: AccountSession
  @ObservationIgnored private var feed: PostQuotesFeed?
  @ObservationIgnored private var sync: (any AccountSync)?
  @ObservationIgnored private var isMobileData = false
  /// The stored quotes go on below this one; nil: all of them are listed.
  @ObservationIgnored private var below: TimelineCursor?
  /// The reads of the first page begun, and the newest one listed.
  @ObservationIgnored private var reads = (begun: 0, taken: 0)
  @ObservationIgnored private var isReadingOn = false
  /// What the next question asks for: with these tags what is older than that second; empty: everything.
  @ObservationIgnored private var older: [PostQuotesFeed.Tag: Int64] = [:]
  @ObservationIgnored private var question: Task<Void, Never>?
  /// A question ended, and why it brought no whole answer.
  @ObservationIgnored private var isAsked = false
  @ObservationIgnored private var failure: String?
  /// The reader moved the list since it was read from the top.
  @ObservationIgnored private var isMoved = false

  init(session: AccountSession, post: EventID) {
    (self.session, self.post) = (session, post)
    pulls = ListPulls(session.pullHost)
    source = PostQuotesSource(links: session.links, mutes: session.mutes.rules) {
      ResolverDisplay.shared.image($0, $1) != nil
    }
    source.opensWarnings = { AppPreferences.shared.opensWarnings }
  }

  func run() async {
    question?.cancel()
    (feed, sync, question, failure, isAsked, older) = (nil, nil, nil, nil, false, [:])
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
    } catch {
      problem = ProfileTimelineModel.readProblem
      return settleEnd()
    }
    let rules = session.mutes.rules
    source.setMutes(rules)
    let feed = PostQuotesFeed(store: inputs.store, post: post, mutes: rules, spam: await session.spamRules())
    (self.feed, problem) = (feed, nil)
    await readNewest()
    let first = await HomeTimelineModel.firstState(inputs.sync)
    guard !Task.isCancelled, self.feed === feed else { return }
    if session.mutes.rules.version > rules.version { setMutes(session.mutes.rules) }
    (sync, isMobileData) = (inputs.sync, first.mobileData)
    let resolvers = source.connect(inputs.resolvers, network: first.resolveNetwork)
    let mode = Task { await self.follow(inputs.sync, from: first) }
    ask()
    defer {
      mode.cancel()
      resolvers?.end()
      if self.feed === feed { question?.cancel() }
    }
    for await batch in inputs.events where !batch.isEmpty { await take(batch, feed) }
  }

  /// Mobile data mode reaches the resolvers, and the relays are asked again when the network comes back.
  private func follow(_ sync: any AccountSync, from first: SyncState) async {
    var before = first
    for await state in await sync.states() {
      isMobileData = state.mobileData
      if state.resolveNetwork != before.resolveNetwork {
        source.setMobileData(state.mobileData, picturesWait: state.picturesWait)
      }
      if before.paused == .networkPathDown, state.paused != .networkPathDown { ask() }
      before = state
    }
  }

  // MARK: The store

  /// A batch the store inserted: quotes of the post, or something about one that shows.
  private func take(_ batch: [Event], _ feed: PostQuotesFeed) async {
    if batch.contains(where: { $0.isQuote(of: post) }) { await readNewest() }
    let concerns = source.concerns(batch)
    guard !concerns.isEmpty, let page = try? await feed.judged(concerns), self.feed === feed else { return }
    source.receive(page)
    judgeAgain(after: page)
  }

  /// Reads the first page. `anew`: for a pull, whose list starts over.
  private func readNewest(anew: Bool = false) async {
    reads.begun += 1
    let number = reads.begun
    guard let read = await read({ try await $0.posts() }) else { return settleEnd() }
    // One that began later may have been quicker, and has more.
    guard number > reads.taken else { return }
    reads.taken = number
    if anew {
      source.restart(with: read.page)
      (below, isMoved) = (read.next, false)
    } else {
      source.take(read.page, growsAtEnd: isMoved)
      if let next = read.next { if !source.reaches(below: next) { below = next } } else { below = nil }
    }
    judgeAgain(after: read.page)
    settleEnd()
  }

  /// The next stored quotes.
  private func readOn() async {
    let cursor = below ?? source.last
    guard let read = await read({ try await $0.posts(below: cursor) }) else { return }
    below = read.next
    source.take(read.page, growsAtEnd: true)
    judgeAgain(after: read.page)
  }

  private func read(_ page: (PostQuotesFeed) async throws -> SearchPosts) async -> SearchPosts? {
    guard let feed else { return nil }
    let read = try? await page(feed)
    guard self.feed === feed, !Task.isCancelled else { return nil }
    let problem = read == nil ? ProfileTimelineModel.readProblem : nil
    if problem != self.problem { self.problem = problem }
    return read
  }

  // MARK: The relays

  /// Asks for the quotes by both tags, or, once that was done, for those older than what came then.
  private func ask(until pull: PullRound? = nil) {
    guard let sync, let feed else {
      pull?.hear(.ended)
      return
    }
    question?.cancel()
    if pull != nil { older = [:] }
    failure = nil
    question = Task {
      let origin = try? await feed.origin()
      let specs = PostQuotesFeed.Tag.allCases.filter { older.isEmpty || older[$0] != nil }.map { tag in
        (
          tag,
          PostQuotesFeed.spec(
            of: post, by: tag, author: origin?.author, hints: origin?.relays ?? [], until: older[tag],
            isMobileData: isMobileData)
        )
      }
      var ends: [PostQuotesFeed.Tag: QueryEnd] = [:]
      var hasAnswer = false
      await withTaskGroup(of: (PostQuotesFeed.Tag, QueryEnd?, Bool).self) { group in
        for (tag, spec) in specs {
          group.addTask {
            let (end, isAnswered) = await self.ended(spec, on: sync, until: pull)
            return (tag, end, isAnswered)
          }
        }
        for await (tag, end, isAnswered) in group {
          ends[tag] = end
          hasAnswer = hasAnswer || isAnswered
        }
      }
      // Another question took over, or the screen is gone.
      guard !Task.isCancelled, self.sync === sync else { return }
      failure = Self.failure(Array(ends.values), hasAnswer: hasAnswer)
      // What brought no whole answer is asked for again.
      if failure == nil { older = ends.compactMapValues(Self.cut) }
      // The end may be heard before the batches it stored.
      await readNewest()
      if below == nil, source.last != nil { await readOn() }
      guard !Task.isCancelled else { return }
      (question, isAsked) = (nil, true)
      pull?.hear(.ended)
      pulls.first.end()
      settleEnd()
    }
    settleEnd()
  }

  /// Runs `spec` and returns how it ended, and whether a relay answered it.
  private func ended(_ spec: QuerySpec, on sync: any AccountSync, until pull: PullRound?) async -> (QueryEnd?, Bool) {
    var isAnswered = false
    for await update in await sync.query(spec, readsLocal: false) {
      switch update {
      case .answered(let answers):
        isAnswered = true
        // The other tag may still be asked for.
        pull?.hear(answers.goingOn)
        if pull == nil { pulls.first.hear(answers.goingOn) }
      case .ended(let end): return (end, isAnswered || end == .complete)
      case .local, .stored, .found: break
      }
    }
    return (nil, isAnswered)
  }

  /// The newest second from which on a relay has more.
  private static func cut(_ end: QueryEnd) -> Int64? {
    guard case .partial(let reasons) = end else { return nil }
    return reasons.compactMap { if case .cut(_, let second) = $0 { second } else { nil } }.max()
  }

  private static func failure(_ ends: [QueryEnd], hasAnswer: Bool) -> String? {
    ends.lazy.compactMap { ProfileCoverage.failure($0, grew: hasAnswer) }.first
      ?? (ends.contains { PostDetailModel.isUnanswered($0) } ? TimelineEnd.partlyReason : nil)
  }

  // MARK: The row under the quotes

  private func settleEnd() {
    let next: TimelineEnd =
      if let problem {
        .failed(problem)
      } else if isReadingOn {
        .loading
      } else if below != nil {
        .more
      } else if question != nil || !isAsked {
        .loading
      } else if let failure {
        .failed(failure)
      } else {
        older.isEmpty ? .exhausted : .more
      }
    if next != end { end = next }
  }

  /// The row under the quotes shows: the stored ones that follow load by themselves.
  func endAppeared() { if end == .more, below != nil { loadOlder() } }

  /// The next stored quotes, else the relays are asked for older ones, or again.
  func loadOlder() {
    guard below != nil else {
      if question == nil { ask() }
      return
    }
    guard !isReadingOn else { return }
    isReadingOn = true
    Task {
      await readOn()
      isReadingOn = false
      settleEnd()
    }
    settleEnd()
  }

  func moved() { isMoved = true }

  /// Pull to refresh: the mutes as of now, then the relays, and the list from its newest quote on.
  func pull() async {
    guard let feed else { return }
    // In a task of its own: a list that leaves the screen cancels its pull, not the question.
    await Task {
      let pull = pulls.begin()
      let before = Set(source.quotes)
      source.setMutes(session.refreshMutes())
      await judge()
      if pull.answer == nil { ask(until: pull) }
      let answer = await pull.over()
      guard self.feed === feed else { return }
      await readNewest(anew: true)
      pulls.end(answer, hasNew: !before.isSuperset(of: source.quotes))
    }.value
  }

  // MARK: Mutes

  /// The account's mutes changed: what shows dims where it is, and the next pull leaves it out.
  func setMutes(_ rules: MuteRules) {
    source.setMutes(rules)
    Task { await judge() }
  }

  /// The rules may have changed while the page was read: what it brought is judged by those now.
  private func judgeAgain(after page: HomeStorePage) { if source.isOutdated(page) { Task { await judge() } } }

  private func judge() async {
    guard let feed else { return }
    let spam = await session.spamRules()
    if let answer = try? await feed.judge(source.muteRequest, spam: spam) { source.receive(answer) }
  }
}
