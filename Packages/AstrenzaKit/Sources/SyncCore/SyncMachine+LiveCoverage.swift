import AstrenzaCore
import NostrKit
import RelayCore

// What a live stream covered (decision 0002, "Live coverage"): one piece per continuous served stretch, from when the
// stream was served to the last message heard from the relay, recorded when the piece ends. Kept in one place so the
// query layer's shared coverage recorder can take it over (decision 0005).
extension SyncMachine {
  /// The stream reports and the relay's other signs of life.
  mutating func liveInput(_ input: SyncInput, _ output: inout [SyncCommand]) {
    switch input {
    case .streamServed(let relay, let id):
      heardFrom(relay)
      served(relay, id)
    case .streamInterrupted(let relay, let id, let reason):
      // A CLOSED or a NOTICE came from the relay; a connection that went away says nothing.
      if reason != nil { heardFrom(relay) }
      guard relays[relay]?.live == id else { return }
      if reason?.prefix == .authRequired {
        voidPiece(relay)
      } else {
        endPiece(relay, &output)
      }
    case .heard(let relay): heardFrom(relay)
    default: break
    }
  }

  /// A message from the relay arrived on its open connection: the connection was known open now.
  mutating func heardFrom(_ relay: RelayURL) {
    guard statuses[relay]?.link == .open else { return }
    heard[relay] = unixNow
  }

  /// A new send of the relay's stream: nothing of it is served yet.
  mutating func startPieces(_ relay: RelayURL, authors: [PublicKey]) {
    relays[relay]?.liveAuthors = authors
    relays[relay]?.pieceStart = nil
    relays[relay]?.liveServedOnce = false
    relays[relay]?.liveBacklog = []
    relays[relay]?.liveUnstoredNewest = nil
  }

  /// Every chunk of the current send answered EOSE: a piece starts, when the stream went out (or, served again after an
  /// interruption, now), above the oldest event of a full backlog and above any event the store did not write.
  private mutating func served(_ relay: RelayURL, _ id: RequestID) {
    guard let state = relays[relay], state.live == id, state.pieceStart == nil,
      statuses[relay]?.link == .open, !(statuses[relay]?.authQuestionOpen ?? false)
    else { return }
    var start = state.liveServedOnce ? unixNow : (state.liveSent ?? unixNow)
    let full = backlogLimit(relay)
    if state.liveBacklog.count >= full { start = max(start, state.liveBacklog[full - 1] + 1) }
    if let unstored = state.liveUnstoredNewest { start = max(start, unstored + 1) }
    relays[relay]?.pieceStart = start
    relays[relay]?.liveServedOnce = true
    relays[relay]?.liveBacklog = []
  }

  /// As many events as a backlog chunk can hold: the page limit, narrowed by the relay's `max_limit` and a page cap it
  /// was shown to cut at.
  func backlogLimit(_ relay: RelayURL) -> Int {
    let caps = [config.pageLimit, statuses[relay]?.limits.maxLimit, pageCaps.cap(relay: relay, now: now)]
    return max(1, caps.compactMap { $0 }.min() ?? config.pageLimit)
  }

  /// Events of the relay's stream: while it is not served they are its backlog; one the store did not write moves the
  /// piece's start above it.
  mutating func liveReceived(_ relay: RelayURL, _ events: [Event], unstored: Set<EventID>) {
    guard let state = relays[relay] else { return }
    if state.pieceStart == nil {
      let backlog = (state.liveBacklog + events.map(\.createdAt)).sorted(by: >)
      let limit = backlogLimit(relay)
      relays[relay]?.liveBacklog = Array(backlog.prefix(limit))
    }
    guard let newest = events.filter({ unstored.contains($0.id) }).map(\.createdAt).max() else { return }
    relays[relay]?.liveUnstoredNewest = max(state.liveUnstoredNewest ?? newest, newest)
    if let start = state.pieceStart { relays[relay]?.pieceStart = max(start, newest + 1) }
  }

  /// The current piece ends: it is recorded from its start to `liveOverlap` before the last message heard from the
  /// relay, never later, under the stream's shape.
  mutating func endPiece(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard let state = relays[relay], let start = state.pieceStart else { return }
    relays[relay]?.pieceStart = nil
    guard let last = heard[relay], !state.liveAuthors.isEmpty else { return }
    let end = min(last, unixNow) - config.liveOverlap
    guard start <= end else { return }
    let shape = Filter(authors: state.liveAuthors, kinds: config.kinds).shape
    let interval = CoverageInterval(relay: relay, shape: shape, since: start, until: end)
    unconfirmedLive.append(interval)
    output.append(.recordFilterShape(relay, shape))
    output.append(.recordCompleted(interval))
  }

  /// The coverage held, with the live pieces not yet confirmed: where a resume and a stream start.
  var knownCoverage: CoverageSnapshot {
    var known = coverage
    for interval in unconfirmedLive { known.record(interval) }
    return known
  }

  /// The current piece is dropped unrecorded (AUTH, a relay that cannot serve the account).
  mutating func voidPiece(_ relay: RelayURL) {
    relays[relay]?.pieceStart = nil
  }

  /// The connection is no longer open: the piece ended at the last message heard on it, and nothing heard on it counts
  /// for the next one.
  mutating func connectionLeft(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    endPiece(relay, &output)
    heard[relay] = nil
  }
}

extension ChunkEnd {
  /// The relay itself ended the chunk (EOSE or CLOSED), so its connection was open then.
  var isRelayAnswer: Bool {
    switch self {
    case .eose, .closed: true
    default: false
    }
  }
}
