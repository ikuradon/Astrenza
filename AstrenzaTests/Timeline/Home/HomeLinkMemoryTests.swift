import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The account's link memory (decision 0002, "Link previews"): every list the session builds starts from the pages and
/// picture sizes it learned. Its bound is the package's `HomeLinkMemoryTests`.
@MainActor @Suite(.hangCap)
struct HomeLinkMemoryTests {
  let alice = TestSigner(label: "links-alice")
  static let page = "https://example.com/page"
  static let picture = "https://img.example.com/og.png"
  /// What the session learned of the page: a title and a picture, and the picture's size (square: the narrowest
  /// aspect a card takes).
  static func learned() throws -> [ResolveResult] {
    [
      .preview(page, LinkPreview(title: "T", image: picture)),
      .pictureSize(picture, try #require(PictureSize(width: 400, height: 400))),
    ]
  }
  static let card = HomeLinkCardLayout.large(
    aspect: HomeLinkCardLayout.aspects.lowerBound, title: "T", description: nil)

  private func linking(_ second: Int64) -> Event {
    alice.sign(createdAt: second, kind: 1, content: "see \(Self.page)")
  }

  private func card(_ source: HomeTimelineSource?, _ event: Event) -> HomeLinkCardLayout? {
    guard case .post(let post)? = source?.row(HomeTimelineSource.rowID(event.id))?.content else { return nil }
    return HomeTimelineSource.layout(of: post).link
  }

  /// A session whose home sync runs.
  private func session(_ backend: FakeBackend) async throws -> AccountSession {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey])
    await sync.finishDiscovery()
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    return session
  }

  @Test func homeStartsFromTheLinksTheSessionLearned() async throws {
    let backend = FakeBackend()
    let post = linking(100)
    backend.timelineStore = RecordingStore([post])
    let session = try await session(backend)
    session.links.record(try Self.learned())
    let model = HomeTimelineModel(session: session)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.source?.materializer.post(post.id) != nil }
    #expect(card(model.source, post) == Self.card)
  }

  /// The first list of a launch has the card in its shape, without a page read again. A file that is no such file is as
  /// none, and is written again.
  @Test func aRelaunchStartsFromTheLinksOfTheLaunchBefore() async throws {
    let folder = URL.temporaryDirectory.appending(path: "links-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = LinkMemoryFile(url: folder.appending(path: "account.json"))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{\"version\":1,".utf8).write(to: file.url)
    let backend = FakeBackend()
    let post = linking(100)
    backend.timelineStore = RecordingStore([post])
    backend.linkFile = file
    let before = try AccountSession(account: FixtureData.account, backend: backend)
    await before.keptLinks.opened()
    #expect(before.links.known.isEmpty)
    before.links.record(try Self.learned())
    await before.stop()

    let model = HomeTimelineModel(session: try await session(backend))
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.source?.materializer.post(post.id) != nil }
    #expect(card(model.source, post) == Self.card)
  }

  @Test func aProfileStartsFromTheLinksTheSessionLearned() async throws {
    let harness = ProfileModelHarness(label: "links-profile")
    let post = harness.alice.sign(createdAt: 100, kind: 1, content: "see \(Self.page)")
    let (session, _) = try await harness.session(RecordingStore([post]))
    session.links.record(try Self.learned())
    let model = ProfileTimelineModel(session: session, author: harness.alice.publicKey)
    let task = await harness.running(model)
    defer { task.cancel() }
    model.shown?.tick(now: 1)
    #expect(card(model.shown, post) == Self.card)
  }
}
