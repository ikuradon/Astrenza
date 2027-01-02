import AstrenzaDesign
import SwiftUI

extension AccountTabsModel.Tab {
  var title: LocalizedStringKey {
    switch self {
    case .home: "Home"
    case .mentions: "Mentions"
    case .messages: "Messages"
    case .search: "Search"
    case .profile: "Profile"
    }
  }

  var symbol: String {
    switch self {
    case .home: "house"
    case .mentions: "at"
    case .messages: "envelope"
    case .search: "magnifyingglass"
    case .profile: "person.crop.circle"
    }
  }
}

/// The order of the tabs (`AppPreferences.tabs`; docs/spec.md, "Tabs"). Every tab is in it, also the one that makes room
/// for the button for a new post (`ComposePlace`): it has its place again when it comes back.
enum TabOrder {
  typealias Tab = AccountTabsModel.Tab

  static let standard = Tab.allCases

  /// A stored order made whole: a name this version does not know is dropped, and a tab it lacks (a newer one) gets its
  /// default place.
  static func complete(_ stored: [String]) -> [Tab] {
    var tabs: [Tab] = []
    for tab in stored.compactMap(Tab.init) where !tabs.contains(tab) { tabs.append(tab) }
    for (place, tab) in standard.enumerated() where !tabs.contains(tab) {
      tabs.insert(tab, at: min(place, tabs.count))
    }
    return tabs
  }
}

/// The settings' "Tabs": the list to drag into the wanted order, and whether the bar makes room while a list moves.
struct TabOrderView: View {
  @Bindable var preferences: AppPreferences

  var body: some View {
    List {
      Section {
        ForEach(preferences.tabs, id: \.self) { tab in
          Label {
            VStack(alignment: .leading, spacing: Space.hair) {
              Text(tab.title)
              if tab == preferences.composePlace.missing {
                Text("In the menu of your picture on Home").font(.role(.detail)).foregroundStyle(.textSecondary)
              }
            }
          } icon: {
            Image(systemName: tab.symbol)
          }
          .accessibilityIdentifier("tabs.\(tab.rawValue)")
        }
        .onMove { preferences.tabs.move(fromOffsets: $0, toOffset: $1) }
      } note: {
        Text("Drag a tab to its place. The order is the same for every account on this device.")
      }
      Button("Restore the default order") { preferences.tabs = TabOrder.standard }
        .disabled(preferences.tabs == TabOrder.standard)
        .accessibilityIdentifier("tabs.restore")
      Section {
        Toggle("Hide the tab bar while scrolling", isOn: $preferences.foldsBar)
          .accessibilityIdentifier("tabs.folds")
      } note: {
        Text("It comes back as soon as the list rests. While VoiceOver is on, it stays.")
      }
    }
    // The handles show at once: there is nothing else to do here.
    .environment(\.editMode, .constant(.active))
    .navigationTitle("Tabs")
    .navigationBarTitleDisplayMode(.inline)
  }
}
