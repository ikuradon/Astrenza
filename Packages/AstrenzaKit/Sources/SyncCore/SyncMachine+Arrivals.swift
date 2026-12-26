import AstrenzaCore
import NostrKit
import RelayCore

// What arrives for the machine's requests: events, with those the store did not write, and their ends.
extension SyncMachine {
  mutating func received(
    _ relay: RelayURL, _ id: RequestID, _ events: [Event], unstored: [EventID], _ output: inout [SyncCommand]
  ) {
    if !events.isEmpty { heardFrom(relay) }
    recorder.noteWrites(relay, events, unstored: Set(unstored), &output)
    switch owners[id] {
    case .page(let rangeID, _) where ranges[rangeID] != nil:
      pageEvents[id, default: []] += events
      let missing = Set(unstored)
      markUnstored(rangeID, events.filter { missing.contains($0.id) })
      if let fill = backfill?.fill, ranges[rangeID]?.fills.contains(fill) ?? false {
        countBackfilled(events.filter { !missing.contains($0.id) })
      }
    case .query(let rangeID, _): queryReceived(rangeID, id, events, unstored: Set(unstored))
    case .live:
      liveReceived(relay, events, unstored: Set(unstored), &output)
      guard !unstored.isEmpty else { return }
      // A live event the store did not write may lie inside a range still paging on this relay, which must then not
      // record coverage over it.
      output.append(.report(.liveUnstored(relay, unstored)))
      let missing = events.filter { Set(unstored).contains($0.id) }
      for rangeID in ranges.keys.sorted() where ranges[rangeID]?.relay == relay {
        markUnstored(rangeID, missing)
      }
      for rangeID in queries.ranges(on: relay) { markQueryUnstored(rangeID, missing) }
    default: return
    }
  }

  /// Notes events of the range the store did not write (those inside its window): its coverage stops above them.
  private mutating func markUnstored(_ rangeID: Int, _ events: [Event]) {
    guard let range = ranges[rangeID] else { return }
    let inside = events.filter { (range.since...range.until).contains($0.createdAt) }
    guard let newest = inside.map(\.createdAt).max() else { return }
    ranges[rangeID]?.unstored += inside.map(\.id)
    ranges[rangeID]?.unstoredNewest = max(range.unstoredNewest ?? newest, newest)
  }

  mutating func finished(_ relay: RelayURL, _ id: RequestID, _ outcome: RequestOutcome, _ output: inout [SyncCommand]) {
    if outcome.ends.contains(where: \.isRelayAnswer) { heardFrom(relay) }
    switch owners.removeValue(forKey: id) {
    case .live(let liveRelay):
      guard relays[liveRelay]?.live == id else { return }
      // Each chunk's end was reported as an interruption, which ended its piece.
      voidPiece(liveRelay)
      relays[liveRelay]?.live = nil
      output.append(.report(.liveEnded(relay, outcome)))
      searchStreamEnded(liveRelay, outcome, &output)
    case .page(let rangeID, let piece):
      let events = pageEvents.removeValue(forKey: id) ?? []
      ranges[rangeID]?.outstanding[id] = nil
      if endsSearch(rangeID, events, outcome, &output) { return }
      if let range = ranges[rangeID] { slicePageEnded(range, outcome: outcome) }
      if let limits = statuses[relay]?.limits { run(rangeID, feeding: .limits(limits), &output) }
      run(rangeID, feeding: .page(piece: piece, events, outcome), &output)
    case .query(let rangeID, let piece):
      let events = pageEvents.removeValue(forKey: id) ?? []
      queries.ranges[rangeID]?.outstanding[id] = nil
      queryPageFinished(rangeID, piece: piece, events, outcome, &output)
    case nil: lateSliceFinished(relay, id, outcome)
    }
  }
}

/// Who a request the machine sent belongs to.
enum RequestOwner: Hashable, Sendable {
  case live(RelayURL)
  case page(range: Int, piece: Int)
  case query(range: Int, piece: Int)
}
