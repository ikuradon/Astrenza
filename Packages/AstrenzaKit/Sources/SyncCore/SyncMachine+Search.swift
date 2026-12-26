import AstrenzaCore
import NostrKit
import RelayCore

/// What a search timeline's relays did that no other timeline meets (docs/spec.md, "Timelines").
public struct SearchAnswers: Hashable, Sendable {
  /// The relays that ended the stream themselves, and how often in a row: they send no new posts by themselves, for now
  /// or at all.
  public internal(set) var streamsEnded: [RelayURL: Int] = [:]
  /// The relays left out for their answer to the search. The next pull or return asks them again.
  var leftOut: Set<RelayURL> = []
  /// What was said of those asked again: it holds until they answer.
  var saidBefore: [RelayURL: String] = [:]
  /// Up to when each relay last answered for its newest posts (Unix seconds), in this run.
  var answeredUntil: [RelayURL: Int64] = [:]
}

// A search (NIP-50) as a timeline (decision 0005, section 4). What it finds, in which order and for how long is the
// relay's to say, so all three are judged by what comes and by nothing the relay says of itself.
extension SyncMachine {
  /// Whether posts in the order a relay sent them can be gone on from below the last: newest first, posts of one second
  /// in any order. A single one out of place is let pass, wherever it stands.
  static func isNewestFirst(_ times: [Int64]) -> Bool {
    func fall(_ times: [Int64]) -> Int? { times.indices.dropLast().first { times[$0] < times[$0 + 1] } }
    guard let place = fall(times) else { return true }
    return [place, place + 1].contains { index in
      var rest = times
      rest.remove(at: index)
      return fall(rest) == nil
    }
  }

  /// A page of a search ended with an answer nothing can go on from: the relay is left out with the reason, and nothing
  /// is claimed for it. What it found is stored and shows all the same. A page that is one of several, a gap's or an
  /// older one's, and was refused ends as any other does.
  mutating func endsSearch(
    _ rangeID: Int, _ events: [Event], _ outcome: RequestOutcome, _ output: inout [SyncCommand]
  ) -> Bool {
    guard config.isSearch, let range = ranges[rangeID] else { return false }
    if outcome.ends.contains(where: { if case .eose = $0 { true } else { false } }) {
      search.saidBefore[range.relay] = nil
    }
    guard outcome.ends.count == 1, let end = outcome.ends.first else { return false }
    let words: String
    if case .eose = end {
      guard !Self.isNewestFirst(events.map(\.createdAt)) else { return false }
      words = LeftOutReason.sortsByFitWords
      // It did answer, which a pull waits to hear.
      if range.purpose == .resume { output.append(.report(.resumed(range.relay, .gap(range.since...range.until)))) }
    } else {
      guard range.purpose == .resume, let refusal = Self.refusal(end) else { return false }
      words = refusal
    }
    search.leftOut.insert(range.relay)
    routeCannotServe(range.relay, reason: words, &output)
    return true
  }

  /// The words a relay refused a search with; nil: it did not, or only for now.
  private static func refusal(_ end: ChunkEnd) -> String? {
    switch end {
    case .closed(let reason) where reason.prefix != .rateLimited: LeftOutReason.searchRefusedWords + reason.raw
    // The machine of the AUTH keeps a relay that wants one for searches alone among those that serve the account.
    case .refused(let words)
    where [
      AuthMachine.needsSigner, AuthMachine.declined, AuthMachine.notPermitted,
      AuthMachine.noLongerPermitted,
    ].contains(words) || words.hasPrefix(AuthMachine.refusedByRelay): words
    default: nil
    }
  }

  // MARK: - The stream

  /// The relay ended the stream. One it had served is asked for again a while later, each time in a row later still; one
  /// it had not is asked for with the next resume.
  mutating func searchStreamEnded(_ relay: RelayURL, _ outcome: RequestOutcome, _ output: inout [SyncCommand]) {
    guard config.isSearch, relays[relay] != nil,
      outcome.ends.contains(where: { if case .closed = $0 { true } else { false } })
    else { return }
    let times = (search.streamsEnded[relay] ?? 0) + 1
    search.streamsEnded[relay] = times
    guard relays[relay]?.liveServedOnce == true else { return }
    var wait = config.searchAgain
    for _ in 1..<times where wait < config.longestSearchAgain { wait = min(wait * 2, config.longestSearchAgain) }
    output.append(.scheduleTimer(.search(relay), at: now + wait))
  }

  /// A relay that had ended the stream serves it again: whether it stays is seen a while later.
  mutating func searchStreamServed(_ relay: RelayURL, _ id: RequestID, _ output: inout [SyncCommand]) {
    guard search.streamsEnded[relay] != nil, relays[relay]?.live == id else { return }
    output.append(.scheduleTimer(.search(relay), at: now + config.searchAgain))
  }

  /// The relay ended the stream, and its connection went with the last request, or comes back for the next: nothing is
  /// wrong with it, also when it was the relay that closed the connection.
  func isResting(_ relay: RelayURL) -> Bool {
    guard search.streamsEnded[relay] != nil, let status = statuses[relay] else { return false }
    if waitsForNextLook(relay) { return [.idle, .connecting, .waiting].contains(status.link) }
    return status.failures == 0 && [.idle, .connecting].contains(status.link)
  }

  /// The relay ended the stream, and nothing is to be sent there before it is asked again (`lookAtSearch`). A stream
  /// queued meanwhile would connect to it at once, however long it is to be left alone.
  func waitsForNextLook(_ relay: RelayURL) -> Bool {
    search.streamsEnded[relay] != nil && relays[relay]?.live == nil && relays[relay]?.liveWanted == false
  }

  /// A page of the relay's newest posts was recorded. What came after it is no gap while the relay ends its streams:
  /// not by itself, nor while the relay is asked again or when it does not answer then (`withLiveTime`).
  mutating func searchAnswered(_ range: SyncRange, until second: Int64) {
    if config.isSearch, range.purpose == .resume { search.answeredUntil[range.relay] = second }
  }

  /// One whose connection failed, or that waits for the network, is asked when that is over, as any other relay is.
  mutating func lookAtSearch(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard search.streamsEnded[relay] != nil, let state = relays[relay],
      statuses[relay]?.link == .open || isResting(relay)
    else { return }
    if state.live != nil {
      if state.liveServedOnce { search.streamsEnded[relay] = nil }
    } else if canPage {
      queueResume([relay], &output)
    }
  }

  /// The user pulled, the app came back or a network path did.
  mutating func everyoneAgain(_ output: inout [SyncCommand]) {
    askSearchAgain(&output)
    liftDegradations(&output)
  }

  /// Everybody left out for an answer is asked again, and the waits start over. Not whenever degradations are lifted:
  /// that happens at each failed connection too, while the search's other relays are down.
  private mutating func askSearchAgain(_ output: inout [SyncCommand]) {
    guard config.isSearch else { return }
    for relay in search.streamsEnded.keys { search.streamsEnded[relay] = 0 }
    let again = search.leftOut
    guard !again.isEmpty else { return }
    search.leftOut = []
    for relay in again { search.saidBefore[relay] = cannotServe.removeValue(forKey: relay) }
    if account != nil { apply(replan(), &output) }
  }

  /// The shell knows that the relay cannot serve. That holds over what its answer said, and no pull asks it again.
  mutating func forgetAnswer(of relay: RelayURL) {
    search.saidBefore[relay] = nil
    if search.leftOut.remove(relay) != nil { cannotServe[relay] = nil }
  }
}
