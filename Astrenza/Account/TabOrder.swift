import Observation
import SwiftUI

extension AccountTabsModel.Tab {
  var title: LocalizedStringKey {
    switch self {
    case .home: "Home"
    case .mentions: "Mentions"
    case .messages: "Messages"
    case .search: "Search"
    case .profile: "Profile"
    case .settings: "Settings"
    }
  }

  var symbol: String {
    switch self {
    case .home: "house"
    case .mentions: "at"
    case .messages: "envelope"
    case .search: "magnifyingglass"
    case .profile: "person.crop.circle"
    case .settings: "gearshape"
    }
  }
}

/// The order of the tabs, one for the whole app (docs/spec.md, "Tabs"). Every tab is in it: none can be hidden, so
/// Settings, where the order is changed, is always there.
@MainActor @Observable
final class TabOrder {
  typealias Tab = AccountTabsModel.Tab

  private(set) var tabs: [Tab]
  @ObservationIgnored private let backend: any AccountBackend

  init(backend: any AccountBackend) {
    self.backend = backend
    tabs = Self.complete(backend.tabOrder)
  }

  var isDefault: Bool { tabs == Tab.allCases }

  func move(from offsets: IndexSet, to offset: Int) {
    tabs.move(fromOffsets: offsets, toOffset: offset)
    backend.tabOrder = tabs.map(\.rawValue)
  }

  /// Nothing is stored for the default, so a later version's default reaches who never changed it.
  func restoreDefault() {
    tabs = Tab.allCases
    backend.tabOrder = []
  }

  /// A stored order made whole: a name this version does not know is dropped, and a tab it lacks (a newer one) gets its
  /// default place.
  static func complete(_ stored: [String]) -> [Tab] {
    var tabs: [Tab] = []
    for tab in stored.compactMap(Tab.init) where !tabs.contains(tab) { tabs.append(tab) }
    for (place, tab) in Tab.allCases.enumerated() where !tabs.contains(tab) {
      tabs.insert(tab, at: min(place, tabs.count))
    }
    return tabs
  }
}

/// The settings' "Tabs": the list to drag into the wanted order.
struct TabOrderView: View {
  let order: TabOrder

  var body: some View {
    List {
      Section {
        ForEach(order.tabs, id: \.self) { tab in
          Label(tab.title, systemImage: tab.symbol)
            .accessibilityIdentifier("tabs.\(tab.rawValue)")
        }
        .onMove { order.move(from: $0, to: $1) }
      } footer: {
        Text("Drag a tab to its place. The order is the same for every account on this device.")
      }
      Button("Restore the default order") { order.restoreDefault() }
        .disabled(order.isDefault)
        .accessibilityIdentifier("tabs.restore")
    }
    // The handles show at once: there is nothing else to do here.
    .environment(\.editMode, .constant(.active))
    .navigationTitle("Tabs")
    .navigationBarTitleDisplayMode(.inline)
  }
}
