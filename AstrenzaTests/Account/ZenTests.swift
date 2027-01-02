import DebugTimelineWorld
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// "Zen mode" (docs/spec.md): what stands beside the posts goes, and what was chosen for it stays.
@MainActor @Suite(.hangCap)
struct ZenTests {
  @Test(arguments: [RowLook(), RowLook(density: .compact, pictures: .small, buttons: .hidden)])
  func itHidesWithoutWritingOverAChoice(look: RowLook) {
    let preferences = AppPreferences(store: MemoryPreferences())
    (preferences.rows, preferences.composePlace.spot.edge) = (look, .left)
    let place = preferences.composePlace
    preferences.isZen = true
    #expect(preferences.shownRows.buttons == .hidden && preferences.shownRows.density == look.density)
    #expect(preferences.takesBarAway && !preferences.floatsCompose)
    #expect(preferences.rows == look && !preferences.foldsBar && preferences.composePlace == place)
    preferences.isZen = false
    #expect(preferences.shownRows == look && !preferences.takesBarAway && preferences.floatsCompose)
  }

  @Test func noTabSaysWhatIsNew() async throws {
    AppPreferences.shared = AppPreferences(store: MemoryPreferences())
    defer { AppPreferences.shared = AppPreferences(store: MemoryPreferences()) }
    let (backend, alice) = (FakeBackend(), TestSigner(label: "zen-alice"))
    backend.timelineStore = RecordingStore(
      (1...5).map { alice.sign(createdAt: Int64($0) * 100, kind: 1, content: "post \($0)") })
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey])
    await sync.finishDiscovery()
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    let tabs = AccountTabsModel(session: session)
    let run = Task { await tabs.runHome() }
    defer { run.cancel() }
    await eventually { tabs.home.source != nil }
    let source = try #require(tabs.home.source)
    tabs.selection = .profile
    source.hasNew = true
    #expect(tabs.badge(of: .home) != nil)
    #expect(ComposeButton(writing: session.writer) != nil)
    AppPreferences.shared.isZen = true
    #expect(tabs.badge(of: .home) == nil && tabs.spokenBadge(of: .home) == nil)
    #expect(ComposeButton(writing: session.writer) == nil)
  }
}
