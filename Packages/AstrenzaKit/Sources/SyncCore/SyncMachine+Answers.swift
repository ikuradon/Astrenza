import NostrKit
import RelayCore

// Who has answered, for whoever waits (docs/spec.md, "While something loads").
extension SyncMachine {
  /// The relays whose newest pages a resume waits for, also those whose turn did not come yet.
  public var resumingRelays: Set<RelayURL> {
    Set(ranges.values.filter { $0.purpose == .resume }.map(\.relay))
      .union(held.filter { $0.purpose == .resume }.map(\.relay)).union(resumeQueue)
  }

  /// A page of a query range ended. Whoever waits hears of each page that a relay answered, which is how a pull ends,
  /// and of the relay as one that answered only once no other page of it is to come.
  mutating func queryPageFinished(
    _ rangeID: Int, piece: Int, _ events: [Event], _ outcome: RequestOutcome, _ output: inout [SyncCommand]
  ) {
    guard let range = queries.ranges[rangeID] else { return }
    let (query, relay, place) = (range.query, range.relay, output.count)
    var answers = queries.queries[query]?.answers ?? RelayAnswers()
    takeQueryPage(rangeID, piece: piece, events, outcome, &output)
    guard outcome.allEOSE else { return }
    let goesOn =
      queries.ranges(of: query).contains { queries.ranges[$0]?.relay == relay }
      || queries.held.contains { $0.query == query && $0.relay == relay }
    if !goesOn {
      answers.join(RelayAnswers(answered: [relay]))
      queries.queries[query]?.answers = answers
    }
    // Before what the page led to: the end of the query may be among it.
    output.insert(.report(.queryAnswered(query, answers)), at: place)
  }
}
