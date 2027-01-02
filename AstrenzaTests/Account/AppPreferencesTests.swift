import AstrenzaDesign
import Foundation
import HomeTimeline
import Testing
import TimelineSources

@testable import Astrenza

/// What is chosen for the whole app (docs/spec.md, "Settings").
@MainActor
struct AppPreferencesTests {
  /// Under these names earlier versions stored it: nothing chosen there may be lost with an update.
  @Test func whatAnEarlierVersionStoredIsRead() {
    let store = MemoryPreferences()
    store.set(["profile", "home", "mentions", "messages", "search"], forKey: "tabOrder")
    store.set(true, forKey: "absoluteTimes")
    store.set(true, forKey: "remindsOfDescriptions")
    let preferences = AppPreferences(store: store)
    #expect(preferences.tabs == [.profile, .home, .mentions, .messages, .search])
    #expect(preferences.absoluteTimes && preferences.remindsOfDescriptions)
  }

  /// Before anything is chosen the app looks and acts as it did before there was a choice.
  @Test func withoutAChoiceNothingChanges() {
    let preferences = AppPreferences(store: MemoryPreferences())
    #expect(preferences.appearance == .system && preferences.textSize == nil && preferences.rows == RowLook())
    #expect(preferences.accent == .violet && preferences.avatars == .round)
    #expect(preferences.haptics == .gestures && !preferences.developerMode && !preferences.linksOpenTheirApps)
    #expect(preferences.linkPlace == .app && preferences.swipes == SwipeChoices())
    #expect(preferences.postPages == WebPages() && preferences.articlePages == WebPages())
    #expect(!preferences.remindsOfDescriptions && !preferences.namesApp)
    #expect(preferences.tellsQuoted && !preferences.sounds && preferences.composePlace == ComposePlace())
    #expect(!preferences.composesFromEdge && !preferences.masksPeople && !preferences.foldsBar)
    #expect(!preferences.isZen)
  }

  /// "Haptics" was a switch: whoever had it off feels nothing after an update either.
  @Test func theSwitchForHapticsBecomesAChoice() {
    for (isOn, haptics) in [(false, Haptics.none), (true, .gestures)] {
      let store = MemoryPreferences()
      store.set(isOn, forKey: "haptics")
      #expect(AppPreferences(store: store).haptics == haptics)
    }
  }

  @Test func everyChoiceIsKept() throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let chosen = AppPreferences(store: try files.backend().preferences)
    chosen.absoluteTimes = true
    chosen.remindsOfDescriptions = true
    chosen.namesApp = true
    chosen.appearance = .dark
    chosen.textSize = .accessibility2
    (chosen.accent, chosen.avatars) = (.cherry, .square)
    chosen.rows = RowLook(density: .compact, pictures: .medium, buttons: .hidden)
    chosen.masksPeople = true
    chosen.linkPlace = .browser
    chosen.linksOpenTheirApps = true
    chosen.postPages.viewer = .jumble
    chosen.articlePages = WebPages(viewer: .own, address: "example.com/read")
    chosen.swipes[.longRight] = .zap
    chosen.swipes[.shortLeft] = nil
    chosen.haptics = .buttons
    chosen.sounds = true
    chosen.tellsQuoted = false
    chosen.developerMode = true
    chosen.composePlace = ComposePlace(
      isInBar: true, spot: ComposeSpot(edge: .left, height: 0.4), slot: .right, replaced: .search)
    chosen.composesFromEdge = true
    chosen.foldsBar = true
    chosen.isZen = true
    let next = AppPreferences(store: try files.backend().preferences)
    #expect(next.absoluteTimes && next.appearance == .dark && next.textSize == .accessibility2)
    #expect(next.accent == .cherry && next.avatars == .square)
    #expect(next.rows == chosen.rows && next.masksPeople && next.swipes == chosen.swipes)
    #expect(next.linkPlace == .browser && next.linksOpenTheirApps)
    #expect(next.postPages == chosen.postPages && next.articlePages == chosen.articlePages)
    #expect(next.haptics == .buttons && next.developerMode && next.remindsOfDescriptions && next.namesApp)
    #expect(next.sounds && !next.tellsQuoted && next.composePlace == chosen.composePlace && next.composesFromEdge)
    #expect(next.foldsBar && next.isZen)
    // The size follows iOS again.
    next.textSize = nil
    #expect(AppPreferences(store: try files.backend().preferences).textSize == nil)
  }

  /// "Show people as planets" is for everybody but the accounts of this phone, and what sends or mutes never asks it.
  @Test func theAccountsOfThePhoneAreNoPlanets() {
    let (own, other) = (HomeFixtures.key(1), HomeFixtures.key(2))
    let backend = FakeBackend()
    backend.accounts = [own, other]
    // Nothing waits in here, so no other test sees it on.
    AppPreferences.shared.masksPeople = true
    defer { AppPreferences.shared.masksPeople = false }
    let writer = AccountWriter(account: own, activity: OwnActivityModel(account: own), backend: backend)
    #expect(writer.petnames.shown.mask == PeopleMask(besides: [own, other]) && writer.petnames.names.mask == nil)
  }

  /// What a later version wrote is no reason to lose the rest.
  @Test func aWordThisVersionDoesNotKnowIsNoChoice() {
    let store = MemoryPreferences()
    store.set("sepia", forKey: "appearance")
    store.set("tiny", forKey: "rowDensity")
    store.set("gold", forKey: "accent")
    store.set("star", forKey: "avatarForm")
    store.set("another", forKey: "postViewer")
    store.set("example.com", forKey: "postAddress")
    store.set("top", forKey: "composeEdge")
    store.set(Double.infinity, forKey: "composeHeight")
    // Its menu leads to the tab that makes room.
    store.set("home", forKey: "composeReplaces")
    store.set(["shortRight": "teleport", "shortLeft": "", "longLeft": "zap"], forKey: "swipes")
    let preferences = AppPreferences(store: store)
    #expect(preferences.appearance == .system && preferences.rows.density == .normal)
    #expect(preferences.accent == .violet && preferences.avatars == .round)
    #expect(preferences.composePlace == ComposePlace())
    #expect(preferences.swipes[.shortRight] == .reply && preferences.swipes[.shortLeft] == nil)
    #expect(preferences.swipes[.longLeft] == .zap)
    #expect(preferences.postPages == WebPages(address: "example.com"))
  }
}
