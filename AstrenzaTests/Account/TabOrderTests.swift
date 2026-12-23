import Foundation
import Testing

@testable import Astrenza

/// The order of the tabs (docs/spec.md, "Tabs").
@MainActor
struct TabOrderTests {
  @Test(arguments: [
    ([], ["home", "mentions", "messages", "search", "profile", "settings"]),
    (
      ["settings", "home", "mentions", "profile"],
      ["settings", "home", "messages", "search", "mentions", "profile"]
    ),
    (["profile", "unknown", "home", "home"], ["profile", "mentions", "messages", "search", "home", "settings"]),
  ])
  func aStoredOrderIsMadeWhole(stored: [String], order: [String]) {
    #expect(TabOrder.complete(stored).map(\.rawValue) == order)
  }

  /// One order for the whole app, kept over a launch.
  @Test func theOrderIsKept() throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let order = TabOrder(backend: try files.backend())
    order.move(from: [5], to: 0)
    #expect(order.tabs == [.settings, .home, .mentions, .messages, .search, .profile])
    let next = TabOrder(backend: try files.backend())
    #expect(next.tabs == order.tabs)
    next.restoreDefault()
    #expect(TabOrder(backend: try files.backend()).isDefault)
  }
}
