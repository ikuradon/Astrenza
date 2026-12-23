import HomeTimeline
import NostrKit
import RelayCore
import SyncCore
import TimelineSources

/// How far before the last time a look for new entries starts: an event can reach a relay long after its date (a client
/// that was offline, a relay that was down).
enum MentionLook: Int, Comparable {
  /// Opening the tab or the app, and every minute on screen.
  case recent
  /// A launch and a pull.
  case deep

  var lead: Int64 { self == .deep ? 3 * 86_400 : 600 }

  static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What the relays' answers to one question are worth together.
enum MentionAnswer: Equatable {
  /// A relay answered it whole.
  case whole
  /// A relay holds more of it than it was asked for.
  case cut
  /// None answered, with what the end row says.
  case silent(String)

  init(_ end: QueryEnd, relays: [RelayURL]) {
    let nobody = Self.silent(ProfileCoverage.failure(end, grew: false) ?? String(localized: "No relay answered"))
    guard case .partial(let reasons) = end else {
      self = .whole
      return
    }
    var without: Set<RelayURL> = []
    var isCut = false
    for reason in reasons {
      switch reason {
      case .stopped(_, .stalled(.pageBudget)), .stopped(_, .stalled(.saturatedSecond)): isCut = true
      case .stopped(let relay, _), .unstored(let relay): without.insert(relay)
      case .paused, .noRelay, .search:
        self = nobody
        return
      case .mobileData: continue
      }
    }
    self = isCut ? .cut : without.count < relays.count ? .whole : nobody
  }
}

/// Only the account's own relays are asked, each of them: others write there. A query that names nobody it reads claims
/// no coverage, so what was asked is told by times (`MentionMarks`), and a question that brought too much is asked again
/// in shorter pieces, the newest first.
extension MentionsTimelineModel {
  static let relayLimit = 8
  static let mobileRelayLimit = 3
  /// Pages one relay may send for a question, and questions a look asks at most.
  private static let lookPages = 10
  private static let lookQuestions = 12
  /// The same for older entries, and how far back the first question goes; each next one doubles it.
  private static let olderPages = 4
  private static let olderQuestions = 6
  static let firstOlderSpan: Int64 = 7 * 86_400
  /// A minute with more than the pages hold is passed: nobody reads it all, and it must not stop the rest.
  private static let shortest: Int64 = 60
  /// Before Nostr: a question that would end earlier asks for everything.
  private static let beginning: Int64 = 1_577_836_800

  // MARK: Relays

  /// The relays to ask, and what waits for them: a relay new to this run is asked as at a launch.
  func follow(_ sync: any AccountSync) async {
    var known: Set<RelayURL> = []
    var (wasReady, wasSettled) = (false, false)
    for await state in await sync.states() {
      guard self.sync === sync else { return }
      let limit = state.mobileData ? Self.mobileRelayLimit : Self.relayLimit
      relays = Array((state.discovery.account?.inboxRelays ?? []).prefix(limit))
      let ready = state.paused == nil && !relays.isEmpty
      // Until then the end row loads: without a relay to ask, or the network, it would say so for a moment.
      let settled = !relays.isEmpty || state.paused != nil || state.discovery.phase == .finished
      let hasNew = !known.isSuperset(of: relays)
      if hasNew {
        known.formUnion(relays)
        owed = .deep
      }
      if (ready && !wasReady) || (settled && !wasSettled), !olderRunning { source?.setEnd(.more) }
      // Not at every state: a relay that does not answer changes the state too.
      if ready, hasNew || !wasReady, let owed { Task { await look(owed) } }
      (wasReady, wasSettled) = (ready, settled)
    }
  }

  /// How the relays answered one question; `nil` when the run ended first. What it brings comes as the store's batches.
  private func ask(since: Int64, until: Int64, pages: Int, of sync: any AccountSync) async -> MentionAnswer? {
    let relays = relays
    guard !relays.isEmpty else { return .silent(String(localized: "No relay to ask")) }
    var spec = QuerySpec(
      authors: [], kinds: [1, 6, 7], tags: ["p": [session.account.hex]], until: until, since: since, pages: pages,
      recordsCoverage: false)
    spec.relays = relays
    for await case .ended(let end) in await sync.query(spec, readsLocal: false) {
      return self.sync === sync ? MentionAnswer(end, relays: relays) : nil
    }
    return nil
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
  }

  private func look(_ look: MentionLook, showsLate: Bool, feed: MentionsFeed, sync: any AccountSync) async {
    let start = clock()
    var since = began - MentionLook.deep.lead
    if let checked = marks.checked {
      since = (look == .recent ? max(checked, reached ?? checked) : checked) - look.lead
    }
    source?.beginEndFill()
    var (top, span, answer) = (start, start - since + 1, MentionAnswer.cut)
    for _ in 0..<Self.lookQuestions where top >= since {
      let bottom = max(since, top - span + 1)
      guard let next = await ask(since: bottom, until: top, pages: Self.lookPages, of: sync) else { return }
      answer = next
      if case .silent = answer { break }
      if answer == .cut, span > Self.shortest {
        span = max(Self.shortest, span / 4)
      } else {
        (top, span) = (bottom - 1, span * 2)
      }
    }
    if case .silent = answer {
      owed = max(owed ?? look, look)
    } else if top < since {
      floor = min(floor, since)
      shownFrom = min(shownFrom, floor)
      change { ($0.checked, $0.floor) = (start, floor) }
    } else {
      reached = start
    }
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
    if moreStored { return await readOn(feed) ? .more : .failed(Self.readProblem) }
    guard floor > 0 else { return .exhausted }
    for _ in 0..<Self.olderQuestions {
      let since = floor - olderSpan > Self.beginning ? floor - olderSpan : 0
      guard let answer = await ask(since: since, until: floor - 1, pages: Self.olderPages, of: sync) else {
        return .more
      }
      if case .silent(let reason) = answer {
        shownFrom = 0
        return await readOn(feed) && moreStored ? .more : .failed(reason)
      }
      if answer == .cut, olderSpan > Self.shortest {
        olderSpan = max(Self.shortest, olderSpan / 8)
        continue
      }
      olderSpan *= 2
      floor = since
      // Not kept while nothing above it was asked for: the next launch would take that for asked as well.
      if marks.checked != nil { change { $0.floor = floor } }
      shownFrom = min(shownFrom, floor)
      guard await readOn(feed) else { return .failed(Self.readProblem) }
      return floor > 0 || moreStored ? .more : .exhausted
    }
    return .more
  }
}
