import AstrenzaCore
import Foundation
import HTTPFetch
import MediaServerCore
import ResolverCore
import Synchronization
import Testing

@testable import Resolvers

/// Link previews through the user's preview server (docs/spec.md, "Preview server").
@Suite(.hangCap)
struct ServerPreviewTests {
  static let page = "https://news.example.com/123"
  static let answer = """
    {"status":"ok","keep":86400,"card":{"url":"\(page)","title":"From the server","text":"散歩",
    "image":{"url":"\(MediaWorld.photo)","width":2000,"height":1501}}}
    """
  static let fromServer = LinkPreview(
    title: "From the server", description: "散歩", image: MediaWorld.photo,
    imageSize: PictureSize(width: 2_000, height: 1_501))
  static let fromSite = LinkPreview(title: "From the site", image: nil)

  /// The linked pages' own sites.
  final class Sites: Sendable {
    private let reads = Mutex<[String]>([])

    var asked: [String] { reads.withLock { $0 } }

    var previews: LinkPreviewLoader {
      LinkPreviewLoader { url throws(HTTPSLoadError) in
        self.reads.withLock { $0.append(url.absoluteString) }
        return HTTPSResource(body: Data("<title>From the site</title>".utf8), mediaType: "text/html")
      }
    }
  }

  let world: MediaWorld
  let sites = Sites()

  init() throws { world = try MediaWorld() }

  @Test func aPageComesFromTheServerAndItsSiteIsNotAsked() async throws {
    let route = try await world.openRoute()
    let bare = "https://news.example.com/bare"
    world.server.set { $0.pages = [Self.page: Self.answer, bare: #"{"status":"none","keep":86400}"#] }
    #expect(await sites.previews.preview(Self.page, by: route) == .read(Self.fromServer))
    #expect(await sites.previews.preview(bare, by: route) == .read(nil), "a plain link, not asked again")
    #expect(sites.asked.isEmpty && world.server.asked == [Self.page, bare])
  }

  /// A site that lets no server read it, as large ones do: on Wi-Fi the phone reads it itself. Where it may not, the
  /// server is not asked in vain before it would say something else.
  @Test func aPageTheServerCannotReadIsReadHereOnWiFiOrOnATap() async throws {
    let route = try await world.openRoute()
    #expect(await sites.previews.preview(Self.page, by: route) == .read(Self.fromSite))
    #expect(world.server.asked.count == 1 && route.status.state == .works)

    route.setNetwork(.mobileData)
    #expect(await sites.previews.preview(Self.page, by: route) == .failed)
    #expect(world.server.asked.count == 1 && sites.asked.count == 1)
    #expect(await sites.previews.preview(Self.page, by: route, tapped: true) == .read(Self.fromSite))
    #expect(world.server.asked.count == 1 && sites.asked.count == 2)

    world.server.set { ($0.now, $0.pages) = ($0.now + 21_600, [Self.page: Self.answer]) }
    #expect(await sites.previews.preview(Self.page, by: route) == .read(Self.fromServer))
    #expect(world.server.asked.count == 2)
  }

  /// The user wants no site to see this phone.
  @Test func withoutTheOriginalSitesNoPageIsReadHere() async throws {
    let route = try await world.openRoute()
    var settings = route.settings
    settings.asksSite = false
    route.apply(settings)
    #expect(await sites.previews.preview(Self.page, by: route) == .failed)
    #expect(await sites.previews.preview(Self.page, by: route, tapped: true) == .failed)
    #expect(sites.asked.isEmpty && world.server.asked.count == 2, "the tap asks the server again")
  }

  /// Pages and pictures share the one short wait for a server that is down. One that is back is found by a page, too.
  @Test func aServerThatIsDownIsLeftAlone() async throws {
    let route = try await world.openRoute()
    world.server.set { $0.mood = .silent }
    for number in 0..<10 {
      #expect(await sites.previews.preview("\(Self.page)/\(number)", by: route) == .read(Self.fromSite))
    }
    _ = await world.images.loadOutcome(MediaWorld.photo, .media, by: route)
    #expect(world.server.asked.count == 3 && sites.asked.count == 10 && route.status.state == .fails)
    world.server.set { ($0.mood, $0.now, $0.pages) = (.well, $0.now + 61, [Self.page: Self.answer]) }
    #expect(await sites.previews.preview(Self.page, by: route) == .read(Self.fromServer))
    #expect(route.status.state == .works)
  }

  /// The day's amount is used up, but a page the server still knows comes: that is no sign that pictures do, so the
  /// app's line about it stays, and the next picture finds out.
  @Test func aGoodPageDoesNotHideThatPicturesFail() async throws {
    let route = try await world.openRoute()
    let pictures = try world.add(3)
    world.server.set { ($0.mood, $0.pages) = (.withoutPictures(429, "limit"), [Self.page: Self.answer]) }
    #expect(await world.images.loadOutcome(pictures[0], .media, by: route) == .ready)
    world.server.set { ($0.now, $0.asked) = ($0.now + 3_601, []) }
    #expect(await sites.previews.preview(Self.page, by: route) == .read(Self.fromServer))
    #expect(route.status.state == .fails)
    #expect(await world.images.loadOutcome(pictures[1], .media, by: route) == .ready)
    #expect(await world.images.loadOutcome(pictures[2], .media, by: route) == .ready)
    #expect(world.server.asked == [Self.page, pictures[1]] && route.status.state == .fails)
  }

  /// The pictures on the screen are on the device, so none is asked for: one link card's passing trouble is not said of
  /// a server that is well again, and another card ends it as well.
  @Test func aPageEndsWhatAPageSaid() async throws {
    let route = try await world.openRoute()
    let second = Self.page + "/2"
    world.server.set { ($0.mood, $0.pages) = (.busy, [Self.page: Self.answer, second: Self.answer]) }
    #expect(await sites.previews.preview(second, by: route) == .read(Self.fromSite) && route.status.state == .fails)
    world.server.set { ($0.mood, $0.now, $0.asked) = (.well, $0.now + 70, []) }
    await route.tryAgain()
    #expect(world.server.asked == [second] && route.status.state == .works)

    world.server.set { $0.mood = .busy }
    #expect(await sites.previews.preview(second, by: route) == .read(Self.fromSite))
    world.server.set { ($0.mood, $0.now) = (.well, $0.now + 61) }
    #expect(await route.check() != nil && route.status.state == .fails, "a good status does not say it")
    #expect(await sites.previews.preview(Self.page, by: route) == .read(Self.fromServer))
    #expect(route.status.state == .works)
  }

  /// Leaving the Wi-Fi is itself what makes the question fail, and on mobile data no site is asked without a tap.
  @Test func noSiteIsAskedOnceThePhoneLeftTheWiFi() async throws {
    let route = try await world.openRoute()
    world.server.set { ($0.mood, $0.meanwhile) = (.silent, { [weak route] in route?.setNetwork(.mobileData) }) }
    #expect(await sites.previews.preview(Self.page, by: route) == .failed)
    route.setNetwork(.wifi)
    #expect(await world.images.loadOutcome(MediaWorld.photo, .media, by: route) == .failed)
    #expect(world.server.asked == [Self.page, MediaWorld.photo])
    #expect(sites.asked.isEmpty && world.sites.asked.isEmpty)
  }

  /// A list on mobile data: the card comes without a tap, with its picture, and no site is asked. In Low Data Mode both
  /// wait for one.
  @Test func aListOnMobileDataReadsItsLinksThroughTheServer() async throws {
    let route = try await world.openRoute(.mobileData)
    var environment = ResolversShellTests.environment(
      nip05: TableNIP05([:]), downloads: FakeDownloads(), previews: sites.previews)
    (environment.images, environment.pictures) = (world.images, route)
    let resolvers = Resolvers(environment: environment)
    let stream = await resolvers.results()
    world.server.set { $0.pages = [Self.page: Self.answer] }
    await resolvers.send(.network(ResolveNetwork(mobileData: true, picturesWait: route.status.loading.waitsForTap)))
    await resolvers.send(.window(visible: [.preview(Self.page)], ahead: []))
    #expect(await ResolversShellTests.collect(stream, count: 1) == [.preview(Self.page, Self.fromServer)])

    route.setNetwork(.lowData)
    await resolvers.send(.network(ResolveNetwork(mobileData: true, picturesWait: route.status.loading.waitsForTap)))
    let second = ResolveJob.preview("https://news.example.com/second")
    await resolvers.send(.window(visible: [second], ahead: []))
    await resolvers.jobsEnded()
    #expect(world.server.asked == [Self.page] && sites.asked.isEmpty)
    await resolvers.send(.tapped(second))
    await resolvers.jobsEnded()
    #expect(world.server.asked.count == 2 && sites.asked.count == 1)
  }

  /// One that does not know the question is well all the same.
  @Test func theServerSaysHowMuchItSent() async throws {
    let route = try await world.openRoute()
    world.server.set { $0.usage = #"{"today":{"sent":5,"originals":9},"month":{"sent":7,"originals":12}}"# }
    let today = try #require(await route.usage()?.today)
    #expect(today.sent == 5 && today.originals == 9)
    world.server.set { $0.usage = "<html>" }
    #expect(await route.usage() == nil && route.status.state != .fails)
  }
}
