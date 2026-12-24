import NostrKit
import RelayCore

// A timeline with posts of its own beside Home (docs/spec.md, "Timelines"). Its people may be Home's too, so the store
// can hold much of theirs and nothing of the others': one start for every author tells a hole from the whole.
extension SyncMachine {
  /// Where every author's gaps start in a timeline of its own (`SyncSetup.shownFrom`); nil for Home, whose authors each
  /// start where the app first covered them (`gapLowerBounds`).
  var ownGapLowerBounds: [PublicKey: Int64]? {
    shownFrom.map { start in Dictionary(plan.follows.map { ($0, start) }) { first, _ in first } }
  }

  /// The subscriptions the relay's live stream takes when it goes out, whether or not it did.
  public func streamRequests(on relay: RelayURL) -> Int {
    guard let state = relays[relay], !state.authors.isEmpty else { return 0 }
    return reqCount(streamFilter(state.authors, since: unixNow), on: relay)
  }

  func streamFilter(_ authors: [PublicKey], since: Int64) -> Filter {
    Filter(authors: authors, kinds: config.kinds, since: since, limit: config.pageLimit)
  }
}

extension [SyncCommand] {
  /// Leaves out the requests cancelled further down the list.
  public mutating func dropTakenBack() {
    let submitted = Set(compactMap { if case .submit(_, let spec) = $0 { spec.id } else { nil } })
    let cancelled = Set(compactMap { if case .cancel(_, let id) = $0 { id } else { nil } })
    let takenBack = submitted.intersection(cancelled)
    removeAll { command in
      switch command {
      case .submit(_, let spec): takenBack.contains(spec.id)
      case .cancel(_, let id): takenBack.contains(id)
      default: false
      }
    }
  }
}
