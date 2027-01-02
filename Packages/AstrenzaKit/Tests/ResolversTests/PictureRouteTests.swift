import AstrenzaCore
import Foundation
import HTTPFetch
import MediaServerCore
import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import Resolvers

/// Pictures through the user's preview server (docs/spec.md, "Preview server").
@Suite(.hangCap)
struct PictureRouteTests {
  static let photo = MediaWorld.photo

  /// Every size the app keeps is the original's, so no box changes its shape: with the copy, after a relaunch, without
  /// the server and once the original came.
  @Test func aSmallCopyKeepsTheOriginalsShapeAndIsNeverTakenForIt() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute()
    #expect(await world.images.loadOutcome(Self.photo, .media, by: route) == .ready)
    let copy = try #require(world.images.image(Self.photo, .media))
    #expect(copy.pixelWidth == 1_320 && copy.sourceWidth == 2_000 && copy.sourceHeight == 1_501 && !copy.isWhole)
    #expect(world.sites.asked.isEmpty && world.server.asked == [Self.photo])

    let sites = world.sites
    let relaunched = ImageCache(pixelSizes: MediaWorld.sizes, directory: world.directory) { sites.download($0, $1) }
    #expect(await relaunched.loadOutcome(Self.photo, .media, mayDownload: false) == .ready)
    let kept = try #require(relaunched.image(Self.photo, .media))
    #expect(kept.sourceWidth == 2_000 && kept.sourceHeight == 1_501 && kept.pixelWidth == 1_320)
    #expect(world.sites.asked.isEmpty && world.server.asked == [Self.photo], "what is on the device asks nobody")

    // The full screen: the copy is no original, which comes from its own site.
    #expect(await relaunched.full(Self.photo) == nil)
    guard case .ready(let original) = await relaunched.original(Self.photo) else { return #expect(Bool(false)) }
    #expect(original.pixelWidth == 2_000 && original.isWhole && world.sites.asked == [Self.photo])
    let files = try FileManager.default.contentsOfDirectory(atPath: world.directory.path)
    #expect(files == [ImageDiskCache.fileName(Self.photo)], "the original takes the copy's place")
  }

  /// The server compresses a picture again that is no larger than its box: the original still shows more.
  @Test func aCopyOfASmallPictureIsNotWhole() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let small = try #require(try world.add(1).first)
    let route = try await world.openRoute()
    #expect(await world.images.loadOutcome(small, .media, by: route) == .ready)
    let copy = try #require(world.images.image(small, .media))
    #expect(copy.pixelWidth == copy.sourceWidth && !copy.isWhole)
    guard case .ready(let original) = await world.images.original(small) else { return #expect(Bool(false)) }
    #expect(original.isWhole)
  }

  /// What is saved and shared is the file as its site has it, also where the lists show a server's copy of it.
  @Test func theBytesToKeepAreTheSites() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute()
    #expect(await world.images.loadOutcome(Self.photo, .media, by: route) == .ready)
    guard case .bytes(let data) = await world.images.originalBytes(Self.photo) else { return #expect(Bool(false)) }
    #expect(world.sites.asked == [Self.photo] && world.server.asked == [Self.photo], "nobody else is asked")
    let site = try #require(URL(string: Self.photo))
    #expect(data == world.sites.fetch(site, .max))
  }

  @Test func aCopyServesWhatNeedsNoMorePixels() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute()
    #expect(await world.images.loadOutcome(Self.photo, .avatar, by: route) == .ready)
    let avatar = try #require(world.images.image(Self.photo, .avatar))
    #expect(avatar.pixelHeight == 240, "its shorter side fills the circle")
    #expect(await world.images.loadOutcome(Self.photo, .media, by: route) == .ready)
    #expect(world.images.image(Self.photo, .media)?.pixelWidth == 1_320 && world.server.asked.count == 2)
    let relaunched = ImageCache(pixelSizes: MediaWorld.sizes, directory: world.directory) { _, _ in .failed }
    for use in [ImageUse.avatar, .mediaCell, .preview] {
      #expect(await relaunched.loadOutcome(Self.photo, use, by: route) == .ready)
    }
    #expect(world.server.asked.count == 2)
  }

  /// A site that refuses servers is no rare case: on Wi-Fi the phone asks it itself, on mobile data the box offers
  /// Load.
  @Test func whatTheServerCannotGetComesFromItsSiteOnWiFiOrOnATap() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    world.server.set { $0.pictures = [:] }
    let route = try await world.openRoute(.mobileData)
    #expect(await world.images.loadOutcome(Self.photo, .media, by: route) == .failed)
    #expect(world.sites.asked.isEmpty && route.status.state == .works)
    #expect(await world.images.loadOutcome(Self.photo, .media, by: route, tapped: true) == .ready)
    #expect(world.sites.asked == [Self.photo])

    let second = try #require(try world.add(1).first)
    world.server.set { $0.pictures = [:] }
    route.setNetwork(.wifi)
    var settings = route.settings
    settings.asksSite = false
    route.apply(settings)
    #expect(await world.images.loadOutcome(second, .media, by: route) == .failed, "the user wants no site to be asked")
    settings.asksSite = true
    route.apply(settings)
    #expect(await world.images.loadOutcome(second, .media, by: route) == .ready)
  }

  /// One that is down costs one short wait, not one for each picture.
  @Test func aServerThatIsDownIsAskedAFewTimesAndThenLeftAlone() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute()
    let pictures = try world.add(12)
    world.server.set { $0.mood = .silent }
    for url in pictures.prefix(10) { #expect(await world.images.loadOutcome(url, .media, by: route) == .ready) }
    #expect(world.server.asked.count == 3 && world.sites.asked.count == 10 && route.status.state == .fails)
    // A minute later one picture finds out that it is back.
    world.server.set { ($0.mood, $0.now) = (.well, $0.now + 61) }
    #expect(await world.images.loadOutcome(pictures[10], .media, by: route) == .ready)
    #expect(world.server.asked.count == 4 && route.status.state == .works)
  }

  /// The one picture that asks after the pause may scroll away before it is answered: the next one asks then.
  @Test func aPictureThatWentByLeavesItsTryToTheNext() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute()
    let pictures = try world.add(5)
    world.server.set { $0.mood = .silent }
    for url in pictures.prefix(3) { _ = await world.images.loadOutcome(url, .media, by: route) }
    #expect(world.server.asked.count == 3 && route.status.state == .fails)
    world.server.set {
      $0.now += 61
      $0.meanwhile = { withUnsafeCurrentTask { $0?.cancel() } }
    }
    _ = await Task { await world.images.loadOutcome(pictures[3], .media, by: route) }.value
    #expect(world.server.asked.count == 4 && route.status.state == .fails)
    world.server.set { ($0.mood, $0.meanwhile) = (.well, nil) }
    #expect(await world.images.loadOutcome(pictures[4], .media, by: route) == .ready)
    #expect(world.server.asked.count == 5 && route.status.state == .works)
  }

  /// Also where nothing else may be asked: only a tap gets through to it.
  @Test(arguments: [(PictureNetwork.mobileData, true), (.wifi, false)])
  func aServerThatIsDownIsLeftAloneWhereNoSiteIsAsked(_ network: PictureNetwork, _ asksSite: Bool) async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute(network)
    var settings = route.settings
    settings.asksSite = asksSite
    route.apply(settings)
    let pictures = try world.add(12)
    world.server.set { $0.mood = .silent }
    for url in pictures { #expect(await world.images.loadOutcome(url, .media, by: route) == .failed) }
    #expect(world.server.asked.count == 3 && route.status.state == .fails)
    // One that lets nobody in any more is asked by one picture, not by every one.
    world.server.set { ($0.mood, $0.isOpen, $0.now) = (.well, false, $0.now + 61) }
    for url in pictures { _ = await world.images.loadOutcome(url, .media, by: route) }
    #expect(world.server.asked.count == 4 && route.status.state == .refuses(.notAllowed))
    #expect(world.sites.asked.isEmpty)
    settings.asksSite = false
    route.apply(settings)
    #expect(await world.images.loadOutcome(pictures[0], .media, by: route, tapped: true) == .failed)
    #expect(world.server.asked.count == 5)
  }

  /// The status is good also when the day's amount is used up: that ends neither the failure nor the pause.
  @Test(arguments: [(429, "limit"), (503, "busy")])
  func aGoodStatusDoesNotHideThatPicturesFail(_ status: Int, _ reason: String) async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute()
    let pictures = try world.add(3)
    world.server.set { $0.mood = .withoutPictures(status, reason) }
    #expect(await world.images.loadOutcome(pictures[0], .media, by: route) == .ready)
    #expect(route.status.state == .fails)
    guard case .answered(let said) = await route.check() else {
      Issue.record("no answer")
      return
    }
    #expect(said.isAllowed && route.status.state == .fails)
    #expect(await world.images.loadOutcome(pictures[1], .media, by: route) == .ready)
    #expect(world.server.asked == [pictures[0], "status"] && world.sites.asked.count == 2)
    // At last a picture finds out that it is over.
    world.server.set { ($0.mood, $0.now) = (.well, $0.now + 3_601) }
    #expect(await world.images.loadOutcome(pictures[2], .media, by: route) == .ready)
    #expect(world.sites.asked.count == 2 && route.status.state == .works)
  }

  /// While the lists have nothing to load, the last picture says whether the server still fails. A limit is taken at its
  /// word, and in Low Data Mode no picture comes without a tap.
  @Test func theLastPictureSaysWhetherTheServerStillFails() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute()
    func tryAgain(_ mood: FakeMediaServer.Mood) async {
      world.server.set { ($0.mood, $0.now, $0.asked) = (mood, $0.now + 70, []) }
      await route.tryAgain()
    }
    world.server.set { $0.mood = .withoutPictures(503, "busy") }
    _ = await world.images.loadOutcome(Self.photo, .media, by: route)
    await tryAgain(.withoutPictures(503, "busy"))
    #expect(world.server.asked == [Self.photo] && route.status.state == .fails)
    await tryAgain(.well)
    #expect(world.server.asked == [Self.photo] && route.status.state == .works)

    let second = try #require(try world.add(1).first)
    world.server.set { $0.mood = .withoutPictures(429, "limit") }
    _ = await world.images.loadOutcome(second, .media, by: route)
    await tryAgain(.well)
    #expect(world.server.asked.isEmpty && route.status.state == .fails)
    route.setNetwork(.lowData)
    await tryAgain(.well)
    #expect(world.server.asked == ["status"])
  }

  /// The server takes larger originals than the phone: one it could not hand over now is not given up.
  @Test func aPictureTooLargeForThePhoneWaitsForTheServer() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute()
    world.sites.add(Self.photo, Data(count: 9 << 20))
    world.server.set { $0.mood = .busy }
    #expect(await world.images.loadOutcome(Self.photo, .media, by: route) == .failed, "not refused")
    #expect(world.sites.asked == [Self.photo])
    #expect(await world.images.loadOutcome(Self.photo, .media) == .refused, "without a server it stays too large")
  }

  @Test func inLowDataModeAPictureWaitsForATapAndThenComesThroughTheServer() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute(.lowData)
    #expect(await world.images.loadOutcome(Self.photo, .media, by: route) == .notCached && world.server.asked.isEmpty)
    #expect(await world.images.loadOutcome(Self.photo, .media, by: route, tapped: true) == .ready)
    #expect(world.server.asked == [Self.photo] && world.sites.asked.isEmpty)
  }

  /// The settings' test: "312 KB instead of 3.1 MB".
  @Test func thePictureOfTheTestSaysWhatItWeighsBothWays() async throws {
    let world = try MediaWorld()
    let route = try await world.openRoute()
    let weight = try #require(await route.weigh(Self.photo))
    #expect(weight.original == 3_120_442 && weight.copy > 0 && weight.copy < weight.original)
    #expect(await route.weigh("https://pics.example.com/gone.jpg") == nil)
  }

  /// The list of one account on mobile data: its pictures come by themselves. In Low Data Mode they wait, also while the
  /// list has not heard of it yet, which must not start the job over and over.
  @Test func aListOnMobileDataLoadsPicturesThroughTheServer() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute(.mobileData)
    var environment = ResolversShellTests.environment(nip05: TableNIP05([:]), downloads: FakeDownloads())
    (environment.images, environment.pictures) = (world.images, route)
    let resolvers = Resolvers(environment: environment)
    await resolvers.send(.network(ResolveNetwork(mobileData: true, picturesWait: route.status.loading.waitsForTap)))
    await resolvers.send(.window(visible: [.image(Self.photo, .media)], ahead: []))
    await resolvers.jobsEnded()
    #expect(world.images.image(Self.photo, .media) != nil && world.sites.asked.isEmpty)

    let second = ResolveJob.image(try #require(try world.add(1).first), .media)
    route.setNetwork(.lowData)
    await resolvers.send(.window(visible: [second], ahead: []))
    await resolvers.jobsEnded()
    #expect(world.server.asked == [Self.photo] && world.sites.asked.isEmpty)
    await resolvers.send(.network(ResolveNetwork(mobileData: true, picturesWait: true)))
    await resolvers.send(.tapped(second))
    await resolvers.jobsEnded()
    #expect(world.server.asked.count == 2 && world.sites.asked.isEmpty)
  }
}
