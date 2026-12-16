import HomeTimeline
import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The account's link memory (decision 0002, "Link previews"): every list the session builds starts from the pages and
/// picture sizes it learned, and it keeps at most `HomeLinkMemory.capacity` of each.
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

  @Test func homeStartsFromTheLinksTheSessionLearned() async throws {
    let backend = FakeBackend()
    let post = linking(100)
    backend.timelineStore = RecordingStore([post])
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey])
    await sync.finishDiscovery()
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    session.links.record(try Self.learned())
    let model = HomeTimelineModel(session: session)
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

  /// Past the bound, the page and the size learned first go: each kind keeps the newest `capacity` it learned.
  @Test func theMemoryKeepsTheNewestPagesAndSizesUpToItsBound() throws {
    let links = HomeLinkMemory()
    let size = try #require(PictureSize(width: 2, height: 1))
    let count = HomeLinkMemory.capacity + 1
    links.record((0..<count).map { .preview("https://example.com/\($0)", nil) })
    links.record((0..<count).map { .pictureSize("https://img.example.com/\($0).png", size) })
    let known = links.known
    var pages: [String] = []
    var sizes: [String] = []
    for result in known {
      switch result {
      case .preview(let url, _): pages.append(url)
      case .pictureSize(let url, _): sizes.append(url)
      default: Issue.record("an unexpected result \(result)")
      }
    }
    #expect(pages == (1..<count).map { "https://example.com/\($0)" })
    #expect(sizes == (1..<count).map { "https://img.example.com/\($0).png" })
  }
}
