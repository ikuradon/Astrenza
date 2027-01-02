import HomeTimeline
import NostrKit
import RelayCore
import StoreCore
import SyncCore
import TimelineSources

/// How far below what a relay was asked for a look asks again: an event can reach a relay long after its date (a client
/// that was offline, a relay that was down).
enum MentionLook: Int, Comparable {
  /// Opening the tab or the app, and every minute on screen.
  case recent
  /// A launch and a pull.
  case deep

  var lead: Int64 { self == .deep ? 3 * 86_400 : 600 }

  static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Only the account's own relays are asked, each of them (`RelayLines`): others write there.
extension MentionsTimelineModel {
  /// Pages one question may take, and the questions for a look and for a stretch of older entries, on each relay.
  private static let pages = 10
  private static let lookQuestions = 12
  private static let olderQuestions = 4
  /// Stretches of older entries one load asks for while none brings an entry; each is twice as long as the one before.
  private static let olderStretches = 6
  static let firstOlderSpan: Int64 = 7 * 86_400
  /// Before Nostr: a stretch that would end earlier asks for everything.
  private static let beginning: Int64 = 1_577_836_800

  // MARK: Relays

  /// The relays to ask, and what waits for them: one that was not asked before is asked as at a launch.
  func follow(_ sync: any AccountSync) async {
    var (wasReady, wasSettled) = (false, false)
    for await state in await sync.states() {
      guard self.sync === sync else { return }
      let limit = state.mobileData ? QueryPlanner.mobileDataOwnRelayLimit : QueryPlanner.ownRelayLimit
      let known = Set(relays)
      relays = Array((state.discovery.account?.inboxRelays ?? []).prefix(limit))
      let ready = state.paused == nil && !relays.isEmpty
      // Until then the end row loads: without a relay to ask, or the network, it would say so for a moment.
      let settled = !relays.isEmpty || state.paused != nil || state.discovery.phase == .finished
      let hasNew = !known.isSuperset(of: relays)
      if hasNew { owed = .deep }
      if (ready && !wasReady) || (settled && !wasSettled), !olderRunning { source?.setEnd(.more) }
      if settled, !ready { looked() }
      // Not at every state: a relay that does not answer changes the state too.
      if ready, hasNew || !wasReady, let owed { Task { await look(owed) } }
      (wasReady, wasSettled) = (ready, settled)
    }
  }

  /// Asks every relay for what it was not asked for of `window` (`RelayLines.ask`).
  private func ask(
    for window: ClosedRange<Int64>, lead: Int64, questions: Int, of sync: any AccountSync, until round: PullRound? = nil
  ) async -> RelayAnswer? {
    let specs = relays.map { relay in
      var spec = QuerySpec(
        authors: [], kinds: MentionsFeed.kinds, tags: ["p": [session.account.hex]], pages: Self.pages)
      spec.relays = [relay]
      return spec
    }
    let stretch = RelayStretch(window: window, lead: lead, questions: questions)
    return await lines.ask(specs, for: stretch, of: sync, until: round) { [weak self] in
      self?.sync === sync
    }
  }

  // MARK: New entries

  /// Looks for new entries, one look at a time: one asked meanwhile runs after it. Without a relay or the network it is
  /// owed until there is one (`follow`). `showsLate`: what lands between shown entries goes in at once.
  func look(_ asked: MentionLook, showsLate: Bool = true) async {
    owed = max(owed ?? asked, asked)
    while let looking { await looking.value }
    guard let look = owed, let sync, feed != nil, !relays.isEmpty else { return }
    owed = nil
    let run = runs
    let task = Task {
      await self.look(look, showsLate: showsLate, sync: sync)
      if runs == run { looking = nil }
    }
    looking = task
    await task.value
    if runs == run, looking == nil { looked() }
  }

  /// Down to where the list goes, and at least to what the tab showed last: the badge counts from there.
  private func look(_ look: MentionLook, showsLate: Bool, sync: any AccountSync) async {
    let run = runs
    source?.beginEndFill()
    let now = max(clock(), floor)
    if look == .deep { askForZapKey() }
    // Until the list has an entry its last row says whom it waits for.
    let isEmpty = source?.rows.contains { $0.content.isPost } == false
    let round = pull ?? PullRound(session.pullHost, isPull: false, telling: isEmpty ? source?.pulls?.first : nil)
    (self.round, pull) = (round, nil)
    let answer = await ask(for: floor...now, lead: look.lead, questions: Self.lookQuestions, of: sync, until: round)
    round.hear(.ended)
    if case .silent = answer { owed = max(owed ?? look, look) }
    if runs == run, let feed { await readNewest(feed) }
    guard runs == run else { return }
    source?.pulls?.first.end()
    source?.endFillEnded()
    if showsLate { source?.showWaitingRows() }
    await count()
  }

  // MARK: Older entries

  func loadOlder() async {
    guard let sync, let feed, !olderRunning else { return }
    let run = runs
    olderRunning = true
    source?.setEnd(.loading)
    let end = await older(feed, sync)
    guard runs == run else { return }
    olderRunning = false
    // A list that was made anew meanwhile goes on by itself.
    source?.setEnd(self.feed === feed ? end : .more)
  }

  /// The next stored entries; when all down to the floor show, the relays are asked below it, and then the stored ones
  /// down to there. When no relay answers, whatever else the store holds shows: more may come between it later.
  private func older(_ feed: MentionsFeed, _ sync: any AccountSync) async -> TimelineEnd {
    if moreStored { return await readOn(feed) == nil ? .failed(Self.readProblem) : .more }
    for _ in 0..<Self.olderStretches where floor > 0 {
      let since = floor - olderSpan > Self.beginning ? floor - olderSpan : 0
      switch await ask(for: since...(floor - 1), lead: 0, questions: Self.olderQuestions, of: sync) {
      case nil: return .more
      case .silent(let reason):
        shownFrom = 0
        return await readOn(feed) != nil && moreStored ? .more : .failed(reason)
      case .asked(let second):
        if second == since { olderSpan *= 2 }
        floor = min(floor, second)
        shownFrom = min(shownFrom, floor)
        guard let brought = await readOn(feed) else { return .failed(Self.readProblem) }
        if brought > 0 || moreStored { return floor > 0 || moreStored ? .more : .exhausted }
      }
    }
    return floor > 0 ? .more : .exhausted
  }
}
