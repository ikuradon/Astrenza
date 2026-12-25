import Foundation
import Testing

@testable import Astrenza

/// What is chosen for the whole app (docs/spec.md, "Settings").
@MainActor
struct AppPreferencesTests {
  /// Under these names earlier versions stored it: nothing chosen there may be lost with an update.
  @Test func whatAnEarlierVersionStoredIsRead() {
    let store = MemoryPreferences()
    store.set(["profile", "home", "mentions", "messages", "search"], forKey: "tabOrder")
    store.set(true, forKey: "absoluteTimes")
    let preferences = AppPreferences(store: store)
    #expect(preferences.tabs == [.profile, .home, .mentions, .messages, .search])
    #expect(preferences.absoluteTimes)
  }

  @Test func aChoiceIsKept() throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    AppPreferences(store: try files.backend().preferences).absoluteTimes = true
    #expect(AppPreferences(store: try files.backend().preferences).absoluteTimes)
  }
}
