import NostrKit
import Sync
import SyncCore

@testable import Astrenza

/// What the fake's queries answer.
extension FakeSync {
  /// How a query of the fake ends: the events stored (to the stored-events subscribers) before its end, the coverage
  /// `queryCoverage` answers from then on (`nil`: unchanged), and the end.
  struct QueryAnswer: Sendable {
    var events: [Event] = []
    var coverage: [ClosedRange<Int64>]?
    var end: QueryEnd = .complete
  }

  func setMuteListAnswer(_ answer: @escaping @Sendable () -> Void) { muteListAnswer = answer }

  func answerMuteList(_ spec: QuerySpec) -> AsyncStream<QueryUpdate> {
    muteListQueries.append(spec)
    muteListAnswer?()
    return AsyncStream { $0.yield(.ended(.complete)) }
  }

  func setPostAnswers(_ answers: [QueryAnswer]) { postAnswers = answers }
  func setOtherAnswers(_ answers: [QueryAnswer]) { otherAnswers = answers }
  func setRelayPosts(_ posts: [Event]) { relayPosts = posts }
  func setTagEnds(_ ends: [QueryEnd]) { tagEnds = ends }
  func setCovered(_ ranges: [ClosedRange<Int64>]) { covered = ranges }
  func setCoveredByTheOthers(_ ranges: [ClosedRange<Int64>]) { coveredByTheOthers = ranges }
}
