import Foundation
import NostrKit
import Testing
import TimelineSources

@testable import Astrenza

/// A `nostr:` link that another app opens (docs/spec.md, "Links from other apps").
@MainActor @Suite(.hangCap)
struct OutsideLinksTests {
  private let backend = FakeBackend()
  private let post = HomeFixtures.event(FixtureData.account, 100, content: "a post").id

  /// A link may be what starts the app.
  @Test func itOpensOnTheTabThatIsShownOnceThereAreTabs() async throws {
    backend.currentAccount = FixtureData.account
    let app = AppModel(backend: backend)
    let tabs = try #require(app.tabs)
    tabs.selection = .search
    app.links.opened(.post(.id(post), NoteHints()))
    #expect(tabs.searchPath.isEmpty)
    await app.launch()
    await eventually { tabs.searchPath.last?.target == .post(.id(post)) }
    // What is open over the tabs makes way.
    tabs.isShowingSettings = true
    app.links.opened(.hashtag("nostr"))
    await eventually { tabs.searchPath.last?.target == .hashtag("nostr") }
    #expect(!tabs.isShowingSettings && tabs.selection == .search)
    app.links.opened(.person(FixtureData.account))
    await eventually { tabs.searchPath.last?.target == .profile(FixtureData.account) }
    await tabs.session.stop()
  }

  @Test func itWaitsUntilNothingIsBeingWritten() async throws {
    backend.currentAccount = FixtureData.account
    let app = AppModel(backend: backend)
    await app.launch()
    let tabs = try #require(app.tabs)
    let composer = UUID()
    tabs.session.writer.isEditingProfile = true
    app.sheets.mark(composer, true)
    app.links.opened(.hashtag("first"))
    app.links.opened(.hashtag("nostr"))
    #expect(app.links.waiting == .hashtag("nostr") && tabs.session.writer.isEditingProfile)
    app.sheets.isGone(composer)
    await eventually { tabs.homePath.last?.target == .hashtag("nostr") }
    #expect(tabs.homePath.count == 1 && app.links.waiting == nil)
    await tabs.session.stop()
  }

  /// Anybody can write a link: a list becomes a timeline only when the user says so.
  @Test func aListIsAddedOnlyWithAYes() async throws {
    backend.currentAccount = FixtureData.account
    let app = AppModel(backend: backend)
    await app.launch()
    let tabs = try #require(app.tabs)
    let list = EventCoordinate(kind: 30_000, pubkey: FixtureData.account, identifier: "friends")
    let link = NostrLink.people(AddressPointer(coordinate: list, relays: ["wss://relay.example.com"]))
    app.links.opened(link)
    await eventually { app.links.notice != nil }
    guard case .asksToAdd(let subject) = app.links.notice else {
      Issue.record("not asked")
      return
    }
    #expect(tabs.timelines.listed.isEmpty)
    app.links.add(subject)
    #expect(tabs.timelines.listed.count == 1 && tabs.timelines.shown == tabs.timelines.listed.first)
    // The same link again shows it.
    tabs.timelines.show(nil)
    tabs.selection = .mentions
    app.links.notice = nil
    app.links.opened(link)
    await eventually { tabs.selection == .home }
    #expect(tabs.timelines.listed.count == 1 && tabs.timelines.shown != nil && app.links.notice == nil)
    await tabs.session.stop()
  }

  @Test func whatItCannotShowItSays() async throws {
    backend.currentAccount = FixtureData.account
    let app = AppModel(backend: backend)
    await app.launch()
    for link in [NostrLink.privateKey, .unknown, .unreadable] {
      app.links.opened(link)
      await eventually { app.links.notice == .refuses(link) }
    }
    #expect(app.tabs?.homePath.isEmpty == true)
    await app.tabs?.session.stop()
  }
}
