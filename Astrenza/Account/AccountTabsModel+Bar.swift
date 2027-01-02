import SwiftUI

/// The tab that makes room for the button for a new post in the tab bar (`ComposePlace`). Its first screen then stands
/// over Home's, and all that it opens comes over that. Not a tab that the bar hides: iOS shows no more than five, puts the
/// others under "More", and ends the app that chooses a hidden one.
extension AccountTabsModel {
  /// The tab that is not in the bar.
  var missing: Tab? { Tab.allCases.first { !bar.contains(.tab($0)) } }

  /// What is chosen in the bar.
  var shownTab: Tab { selection == missing ? .home : selection }

  /// Goes to a tab, wherever it is now. What is open over it stays.
  func show(_ tab: Tab) {
    guard tab == missing else {
      selection = tab
      return
    }
    selection = .home
    if placeOverHome(of: tab) == nil { push(.tab(tab), nil, on: .home) }
  }

  /// Closes what is open over the first screen of a tab.
  func backToFirstScreen(of tab: Tab) {
    guard tab == missing else {
      self[keyPath: path(of: tab)] = []
      return
    }
    if let place = placeOverHome(of: tab) { homePath.removeSubrange((place + 1)...) }
  }

  /// Something is open over the first screen of a tab.
  func isCovered(_ tab: Tab) -> Bool {
    tab == missing ? top(of: tab) != .tab(tab) : !self[keyPath: path(of: tab)].isEmpty
  }

  /// The user chose what the bar holds. Nobody stays at a tab that is gone, and one that is back in the bar is not over
  /// Home as well.
  func barChanged() {
    let chosen = TabOrder.bar(AppPreferences.shared.tabs, AppPreferences.shared.composePlace)
    guard chosen != bar else { return }
    bar = chosen
    selection = shownTab
    for case (let place, .tab(let tab)) in homePath.map(\.target).enumerated() where tab != missing {
      return homePath.removeSubrange(place...)
    }
  }

  func top(of tab: Tab) -> PushedRoute.Target? { self[keyPath: path(of: tab)].last?.target }

  /// The stack that what a tab opens comes onto.
  func path(of tab: Tab) -> ReferenceWritableKeyPath<AccountTabsModel, [PushedRoute]> {
    switch tab {
    case missing: \.homePath
    case .home: \.homePath
    case .mentions: \.mentionsPath
    case .messages: \.messagesPath
    case .search: \.searchPath
    case .profile: \.profilePath
    }
  }

  private func placeOverHome(of tab: Tab) -> Int? { homePath.firstIndex { $0.target == .tab(tab) } }

  // MARK: What is new

  /// The number on a tab, or nothing but a dot. In Zen mode no tab has either.
  func badge(of tab: Tab) -> String? {
    guard !AppPreferences.shared.isZen else { return nil }
    return switch tab {
    case .mentions: mentions.badge
    case .messages: messages.unread > 0 ? messages.unread.formatted() : nil
    // A dot. Home itself has the pill, and asks nobody here how many there are.
    case .home: selection != .home && home.source?.hasNew == true ? "" : nil
    case .search, .profile: nil
    }
  }

  /// The same in words.
  func spokenBadge(of tab: Tab) -> Text? {
    switch badge(of: tab) {
    case ""?: Text("New posts", comment: "VoiceOver, the tab Home: it has a dot")
    case let count?: Text("\(count) new")
    case nil: nil
    }
  }
}
