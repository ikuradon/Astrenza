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

/// What asking for a stretch of time came to, on one relay or on all.
enum MentionAnswer: Equatable {
  /// It was asked for from its newest second down to this one.
  case asked(downTo: Int64)
  /// No answer, with what the end row says.
  case silent(String)
}

/// Only the account's own relays are asked, each of them: others write there. What a relay was asked for is in the
/// store's coverage of that relay, so one that is slow, down or not asked on mobile data is asked later for what it was
/// not asked for, however far the others are, and a question that was cut goes on where it stopped.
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

  /// Asks every relay for what it was not asked for of `window`. Returns down to where all of those have it that
  /// answered: all relays, or, once one has, those within `patience`. The others go on, and what they bring shows when
  /// it comes. `nil`: the run ended.
  private func ask(
    for window: ClosedRange<Int64>, lead: Int64, questions: Int, of sync: any AccountSync
  ) async -> MentionAnswer? {
    let relays = relays
    guard !relays.isEmpty else { return .silent(String(localized: "No relay to ask")) }
    let (answers, answer) = AsyncStream.makeStream(of: MentionAnswer?.self)
    for relay in relays {
      let before = lines[relay]
      lines[relay] = Task {
        await before?.value
        answer.yield(await self.ask(relay, for: window, lead: lead, questions: questions, of: sync))
      }
    }
    var (heard, reached, silent) = (0, Int64?.none, String?.none)
    var deadline: Task<Void, Never>?
    for await one in answers {
      heard += 1
      switch one {
      case .asked(let second):
        reached = max(reached ?? second, second)
        deadline =
          deadline
          ?? Task { [patience] in
            try? await Task.sleep(for: patience)
            answer.finish()
          }
      case .silent(let reason): silent = silent ?? reason
      case nil: break
      }
      if heard == relays.count { break }
    }
    deadline?.cancel()
    guard self.sync === sync else { return nil }
    return reached.map { .asked(downTo: $0) } ?? .silent(silent ?? ProfileCoverage.noAnswer)
  }

  /// Asks one relay for what it was not asked for of `window`, the newest first, and again for the `lead` below each
  /// stretch it was asked for. What it sends comes as the store's batches.
  private func ask(
    _ relay: RelayURL, for window: ClosedRange<Int64>, lead: Int64, questions: Int, of sync: any AccountSync
  ) async -> MentionAnswer? {
    var spec = QuerySpec(authors: [], kinds: MentionsFeed.kinds, tags: ["p": [session.account.hex]], pages: Self.pages)
    spec.relays = [relay]
    spec.asksAgain = true
    (spec.since, spec.until) = (window.lowerBound, window.upperBound)
    var asked = await sync.queryCoverage(spec, leavingOut: []).compactMap { range in
      range.upperBound - lead < range.lowerBound ? nil : range.lowerBound...(range.upperBound - lead)
    }
    for _ in 0..<questions {
      guard let hole = GapReport.subtract(asked, from: window).last else { break }
      (spec.since, spec.until) = (hole.lowerBound, hole.upperBound)
      var end: QueryEnd?
      for await case .ended(let ended) in await sync.query(spec, readsLocal: false) {
        end = ended
        break
      }
      guard let end, self.sync === sync else { return nil }
      // Its pages are in its coverage, down to where they stopped, unless it did not answer.
      guard let top = await sync.queryCoverage(spec, leavingOut: []).last, top.upperBound == hole.upperBound else {
        guard hole.upperBound == window.upperBound else { break }
        return .silent(ProfileCoverage.failure(end, grew: false) ?? ProfileCoverage.noAnswer)
      }
      asked = ClosedRange.merged(asked + [top])
    }
    return .asked(downTo: GapReport.subtract(asked, from: window).last.map { $0.upperBound + 1 } ?? window.lowerBound)
  }

  // MARK: New entries

  /// Looks for new entries, one look at a time: one asked meanwhile runs after it. Without a relay or the network it is
  /// owed until there is one (`follow`). `showsLate`: what lands between shown entries goes in at once.
  func look(_ asked: MentionLook, showsLate: Bool = true) async {
    owed = max(owed ?? asked, asked)
    while let looking { await looking.value }
    guard let look = owed, let sync, let feed, !relays.isEmpty else { return }
    owed = nil
    let task = Task {
      await self.look(look, showsLate: showsLate, feed: feed, sync: sync)
      if self.feed === feed { looking = nil }
    }
    looking = task
    await task.value
    if self.feed === feed, looking == nil { looked() }
  }

  /// Down to where the list goes, and at least to what the tab showed last: the badge counts from there.
  private func look(_ look: MentionLook, showsLate: Bool, feed: MentionsFeed, sync: any AccountSync) async {
    source?.beginEndFill()
    let now = max(clock(), floor)
    if look == .deep { askForZapKey() }
    let answer = await ask(for: floor...now, lead: look.lead, questions: Self.lookQuestions, of: sync)
    if case .silent = answer { owed = max(owed ?? look, look) }
    await readNewest(feed)
    guard self.feed === feed else { return }
    source?.endFillEnded()
    if showsLate { source?.showWaitingChanges() }
    await count()
  }

  // MARK: Older entries

  func loadOlder() async {
    guard let sync, let feed, !olderRunning else { return }
    olderRunning = true
    source?.setEnd(.loading)
    let end = await older(feed, sync)
    guard self.feed === feed else { return }
    olderRunning = false
    source?.setEnd(end)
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
        floor = second
        shownFrom = min(shownFrom, floor)
        guard let brought = await readOn(feed) else { return .failed(Self.readProblem) }
        if brought > 0 || moreStored { return floor > 0 || moreStored ? .more : .exhausted }
      }
    }
    return floor > 0 ? .more : .exhausted
  }
}
