import Foundation
import SwiftUI
import Testing

@testable import Astrenza

/// The order of the tabs (docs/spec.md, "Tabs").
@MainActor
struct TabOrderTests {
  @Test(arguments: [
    ([], ["home", "mentions", "messages", "search", "profile"]),
    // From when the settings were a tab.
    (["settings", "profile", "home", "mentions"], ["profile", "home", "messages", "search", "mentions"]),
    (["profile", "unknown", "home", "home"], ["profile", "mentions", "messages", "search", "home"]),
  ])
  func aStoredOrderIsMadeWhole(stored: [String], order: [String]) {
    #expect(TabOrder.complete(stored).map(\.rawValue) == order)
  }

  /// One order for the whole app, kept over a launch.
  @Test func theOrderIsKept() throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let preferences = AppPreferences(store: try files.backend().preferences)
    preferences.tabs.move(fromOffsets: [4], toOffset: 0)
    #expect(preferences.tabs == [.profile, .home, .mentions, .messages, .search])
    let next = AppPreferences(store: try files.backend().preferences)
    #expect(next.tabs == preferences.tabs)
    next.tabs = TabOrder.standard
    #expect(AppPreferences(store: try files.backend().preferences).tabs == TabOrder.standard)
  }
}
