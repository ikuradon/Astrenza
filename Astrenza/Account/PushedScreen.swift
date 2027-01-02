import Compose
import HomeTimeline
import NostrKit
import TimelineSources

/// A profile, a post's detail, a hashtag's list or a screen of the messages pushed on a tab's navigation stack, and the
/// push's number (the same author pushed twice is two screens, each with its model).
struct PushedRoute: Hashable {
  enum Target: Hashable {
    case profile(PublicKey)
    case post(PostName)
    case conversation(Conversation)
    case messageRequests
    case messageRelays
    /// In lower case, as its tag is written (NIP-24).
    case hashtag(String)
    /// A list that the person's profile opens.
    case page(ProfilePage, of: PublicKey)
    /// The posts that quote it.
    case quotes(EventID)
    /// What somebody wrote around that second.
    case around(PublicKey, Int64)
    /// Home at that second.
    case homeAround(Int64)
    /// Fewer posts of the timeline in the Home tab, for a moment.
    case narrowed
    /// The search in that timeline.
    case timelineSearch
    case diagnostics
    case unrouted(UnroutedPeople)
    /// The first screen of a tab that is not in the bar.
    case tab(AccountTabsModel.Tab)
  }

  let target: Target
  let number: Int

  /// The screen has a place of its own for `WriterBanner`.
  var hasWriterBanner: Bool {
    switch target {
    case .conversation, .profile, .hashtag, .narrowed, .around, .homeAround: true
    case .tab(let tab): tab != .search
    case .post, .messageRequests, .messageRelays, .page, .quotes, .timelineSearch, .diagnostics, .unrouted: false
    }
  }
}

/// The model of a pushed screen.
enum PushedScreen {
  case profile(ProfileTimelineModel)
  case post(PostDetailModel)
  case conversation(ConversationModel)
  /// Screens over what lives with the tabs: they run nothing of their own.
  case messageRequests(MessagesModel)
  case messageRelays(OwnRelaysModel)
  case hashtag(ProfileTimelineModel, String)
  case pins(PinnedPostsModel)
  case followed(FollowedPeople)
  case collected(CollectedPostsModel)
  case quotes(PostQuotesModel)
  case around(PostsAroundModel)
  case home(HomeTimelineModel, around: Int64)
  case search(SearchModel)
  case narrowed(NarrowedTimeline)
  case diagnostics
  case unrouted(UnroutedPeople)

  @MainActor func run() async {
    switch self {
    case .profile(let model), .hashtag(let model, _): await model.run()
    case .post(let model): await model.run()
    case .pins(let model): await model.run()
    case .collected(let model): await model.run()
    case .quotes(let model): await model.run()
    case .around(let model): await model.run()
    case .home(let model, _): await model.run()
    case .search(let model): await model.run()
    case .narrowed(let narrowed): await narrowed.run()
    case .conversation, .messageRequests, .messageRelays, .followed, .diagnostics, .unrouted: break
    }
  }

  @MainActor func setMutes(_ rules: MuteRules) {
    switch self {
    case .profile(let model), .hashtag(let model, _): model.setMutes(rules)
    case .post(let model): model.setMutes(rules)
    case .pins(let model): model.setMutes(rules)
    case .collected(let model): model.setMutes(rules)
    case .quotes(let model): model.setMutes(rules)
    case .around(let model): model.setMutes(rules)
    case .home(let model, _): model.setMutes(rules)
    case .search(let model): model.setMutes(rules)
    case .narrowed(let narrowed): narrowed.model.setMutes(rules)
    // The messages were read again without the people muted.
    case .conversation, .messageRequests, .messageRelays, .followed, .diagnostics, .unrouted: break
    }
  }
}
