import NostrKit
import Observation
import TimelineSources

/// What the list of who did something with a post is open for.
enum PostPeopleStart: Hashable {
  /// Whoever reacted, with whatever emoji.
  case reactions
  case at(PostReactionsPart)

  /// Whose people come first; nil: the emoji in their order.
  var part: PostReactionsPart? { if case .at(let part) = self { part } else { nil } }
}

/// The list of who did something with a post, asked for from its row: a detail made for it (`PostDetailModel.people`),
/// which runs until its sheet has closed.
@MainActor @Observable
final class PostPeople {
  private(set) var model: PostDetailModel?
  @ObservationIgnored private var run: Task<Void, Never>?
  @ObservationIgnored private let session: AccountSession

  init(session: AccountSession) { self.session = session }

  func show(of post: EventID, from start: PostPeopleStart) {
    let model = PostDetailModel(session: session, post: post, people: start)
    self.model = model
    run?.cancel()
    run = Task { await model.run() }
  }

  /// The sheet of them was closed.
  func closed() {
    run?.cancel()
    (model, run) = (nil, nil)
  }
}
