import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// Fewer posts of the timeline in the Home tab, for a moment (docs/spec.md, "Timelines"): a list over it, which leaves
/// it as it is.
@MainActor @Suite(.hangCap)
struct NarrowedTimelineTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "narrowed-alice")

  private func note(_ second: Int64, _ text: String = "words") -> Event {
    alice.sign(createdAt: second, kind: 1, content: "\(text) \(second)")
  }
  private func picture(_ second: Int64) -> Event { note(second, "https://example.com/a.jpg") }
  private func link(_ second: Int64) -> Event { note(second, "https://example.com/page") }

  private func tabs() async throws -> (AccountTabsModel, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey])
    await sync.finishDiscovery()
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    return (AccountTabsModel(session: session), sync)
  }

  /// The model's list once it is there, its first rows applied.
  private func list(_ model: HomeTimelineModel) async throws -> HomeTimelineSource {
    await eventually { model.source != nil }
    let source = try #require(model.source)
    source.tick(now: 1)
    return source
  }

  private func narrowed(_ tabs: AccountTabsModel) throws -> NarrowedTimeline {
    let route = try #require(tabs.homePath.last)
    guard case .narrowed(let narrowed)? = tabs.screen(for: route) else { throw CocoaError(.featureUnsupported) }
    return narrowed
  }

  private func posts(_ source: HomeTimelineSource) -> [Int64] {
    source.rowIDs.compactMap { source.post($0)?.createdAt }
  }

  @Test func itBeginsAtThePostBeingReadAndHomeStaysAsItWas() async throws {
    let events = [note(1_000), picture(900), note(800), link(750), picture(700), note(600)]
    let store = RecordingStore(events)
    backend.timelineStore = store
    let (tabs, sync) = try await tabs()
    let runs = [Task { await tabs.runHome() }, Task { await tabs.runPushed() }]
    defer { for run in runs { run.cancel() } }
    let home = try await list(tabs.home)
    let read = TimelineAnchor(rowID: HomeTimelineSource.rowID(note(800).id), offset: -12)
    home.readingAnchor = read

    #expect(tabs.home.narrowings == [.media, .links, .reposts])
    tabs.narrowHome(to: .media)
    let shown = try narrowed(tabs)
    let pictures = try await list(shown.model)
    #expect(posts(pictures) == [900, 700])
    #expect(pictures.pendingRestore?.rowID == HomeTimelineSource.rowID(picture(700).id), "the next older one that fits")
    // The first follows swap is Home's to hear.
    #expect(tabs.session.followsSwapped != nil)

    // Both lists get what comes.
    let arrived = [note(1_100), picture(1_200)]
    store.add(arrived)
    await sync.store(arrived)
    await eventually {
      pictures.tick(now: 2)
      return posts(pictures) == [1_200, 900, 700]
    }

    // Another narrowing takes the place of this one, on the same screen.
    tabs.narrowHome(to: .links)
    #expect(try narrowed(tabs) === shown && tabs.homePath.count == 1)
    #expect(posts(try await list(shown.model)) == [750])

    tabs.narrowHome(to: .everything)
    #expect(tabs.homePath.isEmpty)
    #expect(tabs.home.source === home && home.readingAnchor == read && tabs.homeRuns == 1)
    #expect(tabs.timelines.listed.isEmpty, "it is no timeline of the user's")
    await eventually {
      home.tick(now: 3)
      return posts(home) == [1_200, 1_100, 1_000, 900, 800, 750, 700, 600]
    }
  }

  /// A timeline with posts of its own keeps its sync, which the narrowed list is read with too.
  @Test func aTimelineWithPostsOfItsOwnIsNarrowedOverTheSyncItHas() async throws {
    backend.timelineStore = RecordingStore([note(1_000), picture(900), note(800)])
    let (tabs, sync) = try await tabs()
    tabs.timelines.add(.own(.home(of: alice.publicKey)))
    tabs.timelines.show(tabs.timelines.listed.first?.id)
    let runs = [Task { await tabs.runHome() }, Task { await tabs.runPushed() }]
    defer { for run in runs { run.cancel() } }
    await eventually { await sync.opened.count == 1 }
    let own = try #require(await sync.opened.last)
    await own.find([alice.publicKey])
    _ = try await list(tabs.home)
    tabs.narrowHome(to: .media)
    let pictures = try await list(try narrowed(tabs).model)
    #expect(posts(pictures) == [900])
    tabs.narrowHome(to: .everything)
    #expect(await sync.opened.count == 1)
    #expect(await !own.isClosed)

    // Another timeline in the Home tab: what was narrowed is not there any more.
    tabs.narrowHome(to: .media)
    tabs.timelines.show(nil)
    #expect(tabs.homePath.isEmpty)
  }

  /// A timeline of pictures has nothing to narrow, and a hashtag no reposts.
  @Test func onlyWhatATimelineCanHaveIsOffered() async throws {
    let (tabs, _) = try await tabs()
    func narrowings(_ contents: UserTimeline.Contents) -> [HomeCondition.Sort] {
      HomeTimelineModel(session: tabs.session, timeline: UserTimeline(contents)).narrowings
    }
    #expect(narrowings(.home(HomeCondition(.media))).isEmpty)
    #expect(narrowings(.home(HomeCondition(languages: ["ja"]))) == [.media, .links, .reposts])
    #expect(narrowings(.own(.hashtag("nostr"))) == [.media, .links])
  }
}
