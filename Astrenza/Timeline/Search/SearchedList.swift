import NostrKit
import TimelineSources

/// The list a search stays in (docs/spec.md, "Search and hashtags"): a person's posts, or the timeline in the Home tab.
struct SearchedList {
  let scope: SearchScope
  /// What the search's screen is called.
  let title: String
  /// Whose posts alone are searched, from their profile: they are never masked there.
  var person: PublicKey?
}

extension AccountTabsModel {
  /// Searches what the Home tab's timeline shows, over it: the whole one, or the fewer posts it is narrowed to. `name`: as
  /// its title has it. A second tap before the screen came does nothing.
  func searchTimeline(named name: String) {
    var shown = home
    if case .narrowed(let narrowed)? = homePath.last.flatMap(screen(for:)) { shown = narrowed.model }
    guard homePath.last?.target != .timelineSearch, let scope = shown.shown?.feed.scope else { return }
    let list = SearchedList(scope: scope, title: String(localized: "Posts in \(name)"))
    push(.timelineSearch, .search(SearchModel(session: session, in: list)), on: .home)
  }
}

extension SearchedList {
  /// What `person` wrote; `name`: what their profile shows.
  init(postsOf person: PublicKey, named name: String) {
    self.init(
      scope: SearchScope(postsOf: person), title: String(localized: "Posts by \(name)"), person: person)
  }
}
