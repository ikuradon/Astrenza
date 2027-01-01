import Sync
import SyncCore
import TimelineSources

extension ListPulls {
  /// Runs `spec` for a list and returns how it ended, and whether a relay answered it. `pull` hears who answered, not
  /// that it is over: the list may ask for something else beside it. Without one, the wait for the first posts does.
  func ended(
    _ spec: QuerySpec, on sync: any AccountSync, until pull: PullRound?
  ) async -> (end: QueryEnd?, isAnswered: Bool) {
    var isAnswered = false
    for await update in await sync.query(spec, readsLocal: false) {
      switch update {
      case .answered(let answers):
        isAnswered = true
        pull?.hear(answers.goingOn)
        if pull == nil { first.hear(answers.goingOn) }
      case .ended(let end): return (end, isAnswered || end == .complete)
      case .local, .stored, .found: break
      }
    }
    return (nil, isAnswered)
  }
}

extension QueryEnd {
  /// The newest second from which on a relay has more.
  var cut: Int64? {
    guard case .partial(let reasons) = self else { return nil }
    return reasons.compactMap { if case .cut(_, let second) = $0 { second } else { nil } }.max()
  }
}
