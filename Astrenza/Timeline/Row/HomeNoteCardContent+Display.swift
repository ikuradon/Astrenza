import HomeTimeline
import TimelineSources

extension HomeNoteCardContent {
  /// The card a home row draws for its post, in the list's modes (`ResolverDisplay`): a repost's target, a
  /// quote's note or the post an activity is about; `nil` when the post has none.
  @MainActor static func card(of post: HomePost, display: ResolverDisplay) -> HomeNoteCardContent? {
    let (mobileData, own) = (display.mobileData, display.ownRelaysOnly)
    return switch post.body {
    case .repost(_, let author, _): .repost(post, targetAuthor: author, mobileData: mobileData, ownRelaysOnly: own)
    case .activity: .activity(post, mobileData: mobileData, ownRelaysOnly: own)
    case .text, .media: post.quote == nil ? nil : .quote(post, mobileData: mobileData, ownRelaysOnly: own)
    }
  }

  /// The tap on the card's load button: the row's list loads its note (R7, the full plan).
  @MainActor static func tapLoad(_ content: HomeNoteCardContent, actions: TimelineRowActions) {
    guard let id = content.load else { return }
    actions.perform(.load(.note(id)))
  }
}
