import Sync
import SyncCore
import TimelineSources

/// What came of a list's question.
struct ListAnswer {
  /// `nil`: the question was cut off.
  var end: QueryEnd?
  /// Whether a relay answered it.
  var isAnswered = false
  /// The newest second from which down a relay that sent some of it may have more, even one that went silent after that.
  var rest: Int64?
}

extension ListPulls {
  /// Runs `spec` for a list. `pull` hears who answered, not that it is over: the list may ask for something else beside
  /// it. Without one, the wait for the first posts does.
  func answer(to spec: QuerySpec, on sync: any AccountSync, until pull: PullRound?) async -> ListAnswer {
    var answer = ListAnswer()
    for await update in await sync.query(spec, readsLocal: false) {
      switch update {
      case .answered(let answers):
        answer.isAnswered = true
        answer.rest = answers.begun.values.max()
        pull?.hear(answers.goingOn)
        if pull == nil { first.hear(answers.goingOn) }
      case .ended(let end):
        answer.end = end
        answer.isAnswered = answer.isAnswered || end == .complete
        answer.rest = [answer.rest, end.cut].compactMap(\.self).max()
        return answer
      case .local, .stored, .found: break
      }
    }
    return answer
  }
}

extension QueryEnd {
  /// The newest second from which on a relay has more.
  var cut: Int64? {
    guard case .partial(let reasons) = self else { return nil }
    return reasons.compactMap { if case .cut(_, let second) = $0 { second } else { nil } }.max()
  }

  /// The app was left, or its network went, before every relay had its time to answer.
  var isPaused: Bool {
    guard case .partial(let reasons) = self else { return false }
    return reasons.contains { if case .stopped(_, .paused) = $0 { true } else { false } }
  }
}
