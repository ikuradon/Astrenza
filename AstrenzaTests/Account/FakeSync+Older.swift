import NostrKit
import RelayCore
import StoreCore
import SyncCore

@testable import Astrenza

extension FakeSync {
  static let oneOfTwo = RelayAnswers(
    asked: [RelayURL("wss://one.example.com"), RelayURL("wss://two.example.com")],
    answered: [RelayURL("wss://one.example.com")])

  func setAnswers(_ answers: RelayAnswers) { self.answers = answers }

  /// How many events of a kind `pageRelay` says it has (NIP-45).
  func setRelayCounts(_ counts: [Int: Int]) { relayCounts = counts }

  func count(_ filter: Filter, on relays: [RelayURL]) async -> Int? {
    relays == [Self.pageRelay] ? filter.kinds.flatMap { $0.first }.flatMap { relayCounts[$0] } : nil
  }

  func setOlderPosts(_ posts: [Event]) { olderPosts = posts }

  func loadOlder(through: Int64, span: Int64, tapped: Bool, below: TimelineCursor?) async -> EndSliceResult {
    let slice = (through - span)...through
    slices.append(slice)
    let posts = olderPosts.filter { slice.contains($0.createdAt) }
    answerStore?.add(posts)
    if !posts.isEmpty { store(posts) }
    store([])
    return EndSliceResult(
      slice: slice, outcome: .answered(holes: false, cut: false), askedDownTo: slice.lowerBound, sent: true,
      posts: posts.count, mark: marks)
  }
}
