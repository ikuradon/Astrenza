import NostrKit

/// A list of a post that its menus open.
enum PostList: CaseIterable {
  case quotes
  case reposts
  case reactions
  case zaps
}

extension AccountTabsModel {
  /// Opens it on the tab shown: the quotes as a screen of their own, the others in a sheet.
  func open(_ list: PostList, of post: EventID) {
    switch list {
    case .quotes: open(quotesOf: post, on: selection)
    case .reposts: people.show(of: post, from: .at(.reposts))
    case .reactions: people.show(of: post, from: .reactions)
    case .zaps: people.show(of: post, from: .at(.zaps))
    }
  }
}
