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
