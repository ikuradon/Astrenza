import AstrenzaCore
import NostrKit
import RelayCore

// The live stream of each relay: one per relay, from the synced upper end minus the overlap, and never holding every
// subscription slot while a range pages there.
extension SyncMachine {
  /// Sends the relay's live stream, unless a range pages there and the stream would take every subscription slot (a
  /// 1-slot relay, or a stream chunked into all of them): then it waits until the relay's ranges end.
  mutating func submitLive(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard let state = relays[relay], !state.authors.isEmpty else { return }
    cancelLive(relay, &output)
    let upper = min(knownCoverage.upper(of: state.authors, on: relay) ?? unixNow, unixNow)
    let since = max(0, upper - config.liveOverlap)
    let filter = Filter(authors: state.authors, kinds: config.kinds, since: since, limit: config.pageLimit)
    let requests = reqCount(filter, on: relay)
    if requests >= slots(relay), othersWaitForSlots(relay) || slicesWaitForSlots(relay) {
      if !othersWaitForSlots(relay) { noteStreamHeldForSlices(relay) }
      relays[relay]?.liveWanted = true
      return
    }
    let id = newRequestID("live")
    startPieces(relay, authors: state.authors)
    owners[id] = .live(relay)
    relays[relay]?.live = id
    relays[relay]?.liveSince = since
    relays[relay]?.liveSent = unixNow
    relays[relay]?.liveWanted = false
    relays[relay]?.liveREQs = requests
    output.append(.submit(relay, RequestSpec(id: id, mode: .stream, filters: [filter], splitKindClasses: true)))
    output.append(.report(.live(relay, since: since)))
    pageUpToLive(relay, &output)
  }

  /// The live stream counts as covered only from when it went out on an open connection (`homeGaps`). The seconds
  /// between where the relay's resume paged up to and that moment are paged for its authors: a connection that opened
  /// after the resume started, or a stream that waited for the resume's pages on a one-slot relay, leaves no gap. A
  /// relay whose resume is queued pages up to its start; after `liveFollowUps` such pages the rest stays a gap.
  ///
  /// Those seconds are paged only once the relay's resume pages ended, and only if each recorded coverage up to its
  /// upper end: coverage above a resume that did not would make the next resume start above it (`resumeGroups`), and
  /// the resume's range would never be paged again. Then the seconds stay a gap until the next resume pages them.
  mutating func pageUpToLive(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard let state = relays[relay], state.live != nil, let sent = state.liveSent, let paged = state.pagedUntil,
      statuses[relay]?.link == .open, canPage, !resumeQueue.contains(relay), !state.authors.isEmpty,
      !state.resumeShort, !resumePaging(relay)
    else { return }
    let since = max(paged + 1, windowStart)
    guard since < sent, state.followUps < config.liveFollowUps else { return }
    relays[relay]?.pagedUntil = sent
    relays[relay]?.followUps += 1
    startRange(RangePlan(relay: relay, purpose: .resume, authors: state.authors, since: since, until: sent), &output)
  }

  /// A resume page of the relay runs or waits for retention.
  func resumePaging(_ relay: RelayURL) -> Bool {
    ranges.values.contains { $0.relay == relay && $0.purpose == .resume }
      || held.contains { $0.relay == relay && $0.purpose == .resume }
  }

  /// Cancels the live stream while ranges page on the relay if it holds every subscription slot (it is sent again when
  /// they end), so a page is never queued behind it for good.
  mutating func yieldSlotsToPages(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard let state = relays[relay], state.live != nil, state.liveREQs >= slots(relay), othersWaitForSlots(relay)
    else { return }
    cancelLive(relay, &output)
    relays[relay]?.liveWanted = true
  }

  /// After the relay's last range ended: the live stream that waited for it goes out, also while the relay is down (the
  /// queued stream is what makes a lazy session reconnect), unless the relay is closed for good.
  mutating func liveAfterRanges(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard let state = relays[relay], state.liveWanted, state.live == nil, pathAvailable, foreground,
      statuses[relay]?.link != .closedForGood, !othersWaitForSlots(relay)
    else { return }
    submitLive(relay, &output)
  }

  /// A range pages on the relay, a fill's next piece waits for the one paging there, or another request of the shell
  /// waits for a slot there: a stream holding every slot would queue them behind it for good, and a stream sent between
  /// two pieces of a fill would be cancelled again by the next (each reopen interrupts its coverage).
  func othersWaitForSlots(_ relay: RelayURL) -> Bool {
    var queued = queueWaits(on: relay)
    #if DEBUG
      if fillMutant == .queueBouncesStream { queued = false }
    #endif
    return slotWanted.contains(relay) || ranges.values.contains(where: { $0.relay == relay })
      || !queries.ranges(on: relay).isEmpty || queued
  }

  /// The shell's other requests on the home sync's sessions: a background discovery fetch shares the relay's session
  /// (decision 0002, "Launch from the stored discovery snapshot"); while it waits, the stream yields its slots as it
  /// does for pages, and goes out again after it.
  mutating func sharedSessions(_ input: SyncInput, _ output: inout [SyncCommand]) {
    switch input {
    case .slotWanted(let relay, let wanted): slotWanted(relay, wanted, &output)
    case .sessionReplaced(let relay): sessionReplaced(relay, &output)
    case .query(let input): queryInput(input, &output)
    default: liveInput(input, &output)
    }
  }

  mutating func slotWanted(_ relay: RelayURL, _ wanted: Bool, _ output: inout [SyncCommand]) {
    if wanted {
      guard slotWanted.insert(relay).inserted else { return }
      yieldSlotsToPages(relay, &output)
    } else {
      guard slotWanted.remove(relay) != nil else { return }
      // The seconds the stream was away for the fetch are paged when it goes out again, with a new follow-up budget:
      // counted against the resume's, a few fetches would use it up and leave those seconds a gap row for good.
      if relays[relay]?.liveWanted == true { relays[relay]?.followUps = 0 }
      liveAfterRanges(relay, &output)
    }
  }

  /// The relay's session was replaced for its role: what it held is gone, but nothing is wrong with the relay. Each
  /// range that paged there pages again from its start on the new session (`restartRange`), and the stream goes out
  /// again, or waits for those pages on a relay whose slots it would take (`submitLive`).
  mutating func sessionReplaced(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    forgetLateRequests(on: relay)
    restartQueryRanges(on: relay, &output)
    guard relays[relay] != nil else { return }
    // The old socket is gone: the piece ends at the last message heard on it.
    connectionLeft(relay, &output)
    if let id = relays[relay]?.live {
      owners[id] = nil
      relays[relay]?.live = nil
      relays[relay]?.liveWanted = true
    }
    for id in ranges.values.filter({ $0.relay == relay }).map(\.id).sorted() { restartRange(id, &output) }
    guard relays[relay]?.liveWanted == true, relays[relay]?.live == nil, pathAvailable, foreground,
      statuses[relay]?.link != .closedForGood
    else { return }
    submitLive(relay, &output)
  }

  /// The subscriptions the relay allows at once (advertised, narrowed by what it refused).
  func slots(_ relay: RelayURL) -> Int {
    statuses[relay]?.limits.maxSubscriptions ?? RelayInformation.defaultMaxSubscriptions
  }

  /// The subscriptions the relay's live stream takes.
  public func liveRequests(on relay: RelayURL) -> Int {
    relays[relay].map { $0.live == nil ? 0 : $0.liveREQs } ?? 0
  }

  /// The REQs a filter goes out as on the relay (chunked by its limits, home kind classes split).
  func reqCount(_ filter: Filter, on relay: RelayURL) -> Int {
    let status = statuses[relay]
    let limits = status?.limits ?? EffectiveLimits(information: RelayInformation(), learned: LearnedLimits())
    let chunks = try? RequestPlanner.plan(
      [filter], splitKindClasses: true, limits: limits, learned: status?.learned ?? LearnedLimits())
    return max(1, chunks?.count ?? 1)
  }

  mutating func cancelLive(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard let id = relays[relay]?.live else { return }
    endPiece(relay, &output)
    relays[relay]?.live = nil
    owners[id] = nil
    output.append(.cancel(relay, id))
  }

  mutating func newRequestID(_ kind: String) -> RequestID {
    nextRequest += 1
    return RequestID("\(config.requestPrefix)-\(kind)-\(nextRequest)")
  }
}
