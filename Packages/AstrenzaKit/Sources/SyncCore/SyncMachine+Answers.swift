import NostrKit
import RelayCore

// Who has answered, for whoever waits (docs/spec.md, "While something loads").
extension SyncMachine {
  /// The relays whose newest pages a resume waits for, also those whose turn did not come yet.
  public var resumingRelays: Set<RelayURL> {
    Set(ranges.values.filter { $0.purpose == .resume }.map(\.relay))
      .union(held.filter { $0.purpose == .resume }.map(\.relay)).union(resumeQueue)
  }

  /// Up to when each relay answered for somebody, for what shows of their gaps (`shownGaps`): what it recorded, and when
  /// it served the stream of people whose newest posts it did not send (`noteServed`).
  func answers(over recorded: CoverageSnapshot) -> CoverageSnapshot {
    var answers = recorded
    for (relay, people) in reach.served {
      for (author, second) in people { answers.takeAnswer(at: second, of: author, on: relay) }
    }
    return answers
  }

  /// A relay's stream runs, and a page of its newest posts was refused or did not come. Nothing of them is recorded, so
  /// that the next resume asks for them again, and nothing of the stream, for it stands above what is missing: but the
  /// relay is there, and has what it did not send. Noted once nobody is asked for these people's newest posts any more,
  /// who may still have them, and kept from then on, or a marker would leave at every pull and come back.
  mutating func noteServed() {
    let short = relays.filter { $0.value.resumeShort && $0.value.pieceStart != nil }
    guard !short.isEmpty else { return }
    let asked = resumingRelays.union(reach.late)
    for (relay, state) in short where !asked.contains(relay) {
      for author in state.liveAuthors where !(plan.relaysByAuthor[author] ?? []).contains(where: asked.contains) {
        reach.served[relay, default: [:]][author] = state.liveSent
      }
    }
  }

  /// A page of a query range ended. Whoever waits hears of each page that a relay answered, which is how a pull ends,
  /// and of the relay as one that answered only once no other page of it is to come.
  mutating func queryPageFinished(
    _ rangeID: Int, piece: Int, _ events: [Event], _ outcome: RequestOutcome, _ output: inout [SyncCommand]
  ) {
    guard let range = queries.ranges[rangeID] else { return }
    let (query, relay, place) = (range.query, range.relay, output.count)
    var answers = queries.queries[query]?.answers ?? RelayAnswers()
    let spec = queries.queries[query]?.spec
    takeQueryPage(rangeID, piece: piece, events, outcome, &output)
    guard outcome.allEOSE else { return }
    let open =
      queries.ranges(of: query).compactMap { queries.ranges[$0] }.filter { $0.relay == relay }.map(rest(of:))
      + queries.held.filter { $0.query == query && $0.relay == relay }.map(\.until)
    if let rest = open.max() {
      answers.join(RelayAnswers(begun: [relay: rest]))
    } else {
      answers.join(RelayAnswers(answered: [relay]))
      noteOwnListAnswer(of: relay, to: spec)
    }
    queries.queries[query]?.answers = answers
    // Before what the page led to: the end of the query may be among it.
    output.insert(.report(.queryAnswered(query, answers)), at: place)
  }
}
