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

  /// Opens what somebody wrote around a moment on the tab shown. A second tap before the screen came does nothing.
  func open(around moment: PersonMoment) {
    let target = PushedRoute.Target.around(moment.person, moment.second)
    guard top(of: selection) != target else { return }
    // From the sheet of who reacted: it would lie over the list.
    session.writer.reacting = nil
    let model = PostsAroundModel(
      session: session, postsOf: moment.person, named: moment.name, around: moment.second)
    push(target, .around(model), on: selection)
  }

  /// Whether Home can be shown as it was at `second`. Further down than where its gaps are reported from the store holds
  /// posts of some people only, and nothing there says whose are missing. In Home itself a repost stands at its time
  /// already.
  private func hasHome(around second: Int64) -> Bool {
    guard let floor = session.state.homeFloor, second >= floor else { return false }
    guard selection == .home else { return true }
    return switch top(of: .home) {
    case nil: home.timeline != nil
    case .homeAround: false
    default: true
    }
  }

  /// Nil where `hasHome(around:)` says no.
  func homeOpens(around second: Int64) -> (@MainActor () -> Void)? {
    guard hasHome(around: second) else { return nil }
    return { [weak self] in self?.openHome(around: second) }
  }

  /// Opens Home there on the tab shown, as a list of its own over it.
  private func openHome(around second: Int64) {
    guard top(of: selection) != .homeAround(second) else { return }
    session.writer.reacting = nil
    push(.homeAround(second), .home(home.home(around: second), around: second), on: selection)
  }
}
