import DebugTimelineWorld
import NostrKit
import SwiftUI
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// The tab bar with the button for a new post, as iOS draws it (docs/spec.md, "The compose button").
@MainActor @Suite(.serialized, .hangCap)
struct AccountTabBarTests {
  /// What the user chooses while the button is at the left of the bar, in the place of Messages.
  enum Choice: CaseIterable {
    case anotherTabMakesRoom, anotherPlace, floating, anotherOrder

    @MainActor
    func make(in preferences: AppPreferences) {
      switch self {
      case .anotherTabMakesRoom: preferences.composePlace.replaced = .mentions
      case .anotherPlace: preferences.composePlace.slot = .middle
      case .floating: preferences.composePlace.isInBar = false
      case .anotherOrder: preferences.tabs = [.profile, .messages, .search, .mentions, .home]
      }
    }
  }

  /// The account's screens in a window of their own.
  @MainActor
  private final class Screens {
    let tabs: AccountTabsModel
    let preferences: AppPreferences
    private let window: UIWindow

    init(_ prepare: (AccountTabsModel, AppPreferences) -> Void) async throws {
      let backend = FakeBackend()
      let alice = TestSigner(label: "tab-bar-alice")
      let now = Int64(Date.now.timeIntervalSince1970)
      // In Home, and in Mentions as well.
      backend.timelineStore = RecordingStore(
        (1...40).map { number in
          alice.sign(
            createdAt: now - Int64(number) * 60, kind: 1, tags: [["p", FixtureData.account.hex]],
            content: "post \(number)")
        })
      backend.currentAccount = FixtureData.account
      let app = AppModel(backend: backend)
      await app.launch()
      (tabs, preferences) = (try #require(app.tabs), app.preferences)
      let sync = try #require(backend.lastSync)
      await sync.setAuthors([alice.publicKey])
      await sync.publish(AccountSessionLaunchTests.fromSnapshot)
      prepare(tabs, preferences)
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window = UIWindow(windowScene: scene)
      window.rootViewController = UIHostingController(rootView: AccountTabs(app: app, tabs: tabs))
      window.isHidden = false
      #expect(await AccountTabBarTests.soon { self.bar?.selectedTab != nil })
    }

    func close() async {
      window.isHidden = true
      window.rootViewController = nil
      await tabs.session.stop()
      AppPreferences.shared = AppPreferences(store: MemoryPreferences())
    }

    var bar: UITabBarController? { find(in: window.rootViewController) { _ in true } }
    var hasSheet: Bool { window.rootViewController?.presentedViewController.map { !$0.isBeingPresented } ?? false }

    /// What the bar says, from the left. The button says nothing.
    var words: [String] { bar?.tabs.map(\.title) ?? [] }
    var wanted: [String] {
      TabOrder.bar(preferences.tabs, preferences.composePlace).map { place in
        switch place {
        case .compose: ""
        case .tab(.home): String(localized: "Home")
        case .tab(.mentions): String(localized: "Mentions")
        case .tab(.messages): String(localized: "Messages")
        case .tab(.search): String(localized: "Search")
        case .tab(.profile): String(localized: "Profile")
        }
      }
    }

    /// The list of these rows in the tab that is shown, once it is laid out.
    func list(of source: HomeTimelineSource?) -> CollectionTimelineController? {
      find(in: bar?.selectedViewController) { $0.source === source && $0.heightCache != nil }
    }

    /// A screen comes or goes over the first one of the tab that is shown.
    var isMoving: Bool {
      find(in: bar?.selectedViewController) { (_: UINavigationController) in true }?.transitionCoordinator != nil
    }

    private func find<Found: UIViewController>(in controller: UIViewController?, _ isIt: (Found) -> Bool) -> Found? {
      if let found = controller as? Found, isIt(found) { return found }
      for child in controller?.children ?? [] { if let found = find(in: child, isIt) { return found } }
      return nil
    }
  }

  /// A few seconds at most: what is waited for here did not come at all when it was wrong.
  private static func soon(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<800 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    return condition()
  }

  /// The reader scrolls down in the list of these rows, and where they stop.
  private func read(_ rows: @MainActor () -> HomeTimelineSource?, in screens: Screens) async throws -> TimelineAnchor {
    #expect(await Self.soon { (screens.list(of: rows())?.ids.count ?? 0) > 20 })
    let source = try #require(rows())
    try #require(screens.list(of: source)?.collectionView).contentOffset.y += 900
    #expect(await Self.soon { source.readingAnchor.map { $0.rowID != source.rowIDs.first } ?? false })
    return try #require(source.readingAnchor)
  }

  /// The list of these rows, made anew, stands there.
  private func expect(_ source: HomeTimelineSource?, at place: TimelineAnchor, in screens: Screens) async throws {
    #expect(await Self.soon { screens.list(of: source) != nil })
    let offset = try #require(screens.list(of: source)?.rulerOffset(of: place.rowID))
    #expect(abs(offset - place.offset) < 1, "\(offset) instead of \(place.offset)")
  }

  /// It is chosen in the settings, a sheet over any of the tabs. iOS never came to an end there, or ended the app. The
  /// tab stays, and so does the post that was read in Home.
  @Test(arguments: Choice.allCases)
  func anotherBarLeavesEveryTabWhereItWas(_ choice: Choice) async throws {
    let screens = try await Screens { _, preferences in
      preferences.composePlace = ComposePlace(isInBar: true, slot: .left, replaced: .messages)
    }
    let tabs = screens.tabs
    let place = try await read({ tabs.home.source }, in: screens)
    tabs.selection = .profile
    #expect(await Self.soon { screens.list(of: tabs.profile.shown) != nil })
    tabs.isShowingSettings = true
    #expect(await Self.soon { screens.hasSheet })
    choice.make(in: screens.preferences)
    #expect(await Self.soon { screens.words == screens.wanted }, "\(screens.words)")
    #expect(screens.hasSheet, "the settings closed")
    tabs.isShowingSettings = false
    #expect(await Self.soon { !screens.hasSheet })
    #expect(screens.bar?.selectedTab?.title == String(localized: "Profile") && tabs.selection == .profile)
    #expect(await Self.soon { screens.list(of: tabs.profile.shown) != nil }, "the tab shows another one's screen")
    tabs.selection = .home
    try await expect(tabs.home.source, at: place, in: screens)
    await screens.close()
  }

  /// It is pushed over Home each time it is opened, and is where it was left as it would be in the bar. Nor does a look
  /// at its middle count as one at its newest entry.
  @Test func theTabThatMadeRoomOpensWhereItWasLeft() async throws {
    let screens = try await Screens { _, preferences in
      preferences.composePlace = ComposePlace(isInBar: true, slot: .middle, replaced: .mentions)
    }
    let tabs = screens.tabs
    #expect(await Self.soon { screens.list(of: tabs.home.source) != nil })
    tabs.show(.mentions)
    let place = try await read({ tabs.mentions.source }, in: screens)
    #expect(await Self.soon { tabs.mentions.newestShown == nil })
    tabs.homePath = []
    // No finger is faster: SwiftUI loses what is opened in the very frame in which the one before begins to go.
    #expect(await Self.soon { screens.list(of: tabs.mentions.source) == nil && !screens.isMoving })
    tabs.show(.mentions)
    try await expect(tabs.mentions.source, at: place, in: screens)
    #expect(tabs.mentions.newestShown == nil)
    await screens.close()
  }

  /// A tapped notification of another account opens it at Mentions: Home was not shown yet.
  @Test func theButtonIsNoTabBeforeHomeWasShown() async throws {
    let screens = try await Screens { tabs, preferences in
      preferences.composePlace = ComposePlace(isInBar: true, slot: .middle, replaced: .profile)
      tabs.selection = .mentions
    }
    #expect(await Self.soon { screens.list(of: screens.tabs.mentions.source) != nil })
    let bar = try #require(screens.bar)
    #expect(bar.tabs.count == 5 && bar.tabs[2].title.isEmpty)
    let choices = bar.tabs.map { bar.delegate?.tabBarController?(bar, shouldSelectTab: $0) ?? true }
    #expect(choices == [true, true, false, true, true])
    #expect(bar.selectedTab?.title == String(localized: "Mentions"))
    await screens.close()
  }
}
