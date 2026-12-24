import AstrenzaCore
import Foundation
import HTTPFetch
import MediaServerCore
import ResolverCore
import Testing

@testable import Resolvers

/// What the user's picture server knows of pictures ahead of them (docs/spec.md, "Picture server").
@Suite(.hangCap)
struct ServerFactsTests {
  static let hash = "LEHV6nWB2yk8pyo0adR*.7kCMdnj"
  static let photo = MediaWorld.photo

  let world: MediaWorld

  init() throws {
    world = try MediaWorld()
    world.server.set { $0.blurhashes[Self.photo] = Self.hash }
  }

  /// A list whose pictures come by `route`.
  private func list(_ route: PictureRoute?) -> Resolvers {
    let server = world.server
    var environment = ResolversShellTests.environment(
      nip05: TableNIP05([:]), downloads: FakeDownloads(),
      now: { .seconds(server.state.withLock { $0.now }) })
    (environment.images, environment.pictures) = (world.images, route)
    return Resolvers(environment: environment)
  }

  /// The rows near the screen draw these pictures, of which nobody said enough.
  private func show(_ pictures: [String], in resolvers: Resolvers) async {
    await resolvers.send(.window(visible: [], ahead: []), noteHints: [:], unknownPictures: pictures)
    await resolvers.jobsEnded()
  }

  private func facts(_ width: Int, _ height: Int, _ hash: String? = nil) throws -> PictureFacts {
    PictureFacts(size: try #require(PictureSize(width: width, height: height)), blurhash: hash.flatMap(Blurhash.init))
  }

  /// One question for all of them, and one more only for new ones. What it does not know yet comes with the picture.
  @Test func theServerIsAskedOnceForManyPictures() async throws {
    let resolvers = list(try await world.openRoute())
    let stream = await resolvers.results()
    let plain = try #require(try world.add(1).first)
    let unknown = "https://pics.example.com/unknown.jpg"
    await show([Self.photo, plain, unknown], in: resolvers)
    #expect(
      await ResolversShellTests.collect(stream, count: 1) == [
        .facts([Self.photo: try facts(2_000, 1_501, Self.hash), plain: try facts(40, 30)])
      ])
    await show([plain, unknown], in: resolvers)
    #expect(world.server.state.withLock { $0.factsAsked } == [[Self.photo, plain, unknown]])
    let new = "https://pics.example.com/new.jpg"
    await show([plain, unknown, new], in: resolvers)
    #expect(world.server.state.withLock { $0.factsAsked.last } == [new])
    #expect(world.server.asked.isEmpty && world.sites.asked.isEmpty, "no picture was asked for")
  }

  /// Only the user's own server is asked, and what is on the device asks nobody. In Low Data Mode nothing goes out
  /// before a tap.
  @Test func nobodyIsAskedWithoutAServerOrForWhatIsOnTheDevice() async throws {
    defer { try? FileManager.default.removeItem(at: world.directory) }
    await show([Self.photo], in: list(nil))
    await show([Self.photo], in: list(world.route()))
    let route = try await world.openRoute(.lowData)
    await show([Self.photo], in: list(route))
    route.setNetwork(.mobileData)
    #expect(await world.images.loadOutcome(Self.photo, .avatar, by: route) == .ready)
    await show([Self.photo], in: list(route))
    #expect(world.server.state.withLock { $0.factsAsked }.isEmpty && world.sites.asked.isEmpty)
  }

  /// An older server, one in trouble, or one that is left alone: pictures go on as they do, and it is not asked for
  /// facts again and again.
  @Test func aServerThatCannotSayIsLeftInPeaceAndPicturesGoOn() async throws {
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute()
    let pictures = try world.add(4)
    let resolvers = list(route)
    func asked() -> Int { world.server.state.withLock { $0.factsAsked.count } }
    world.server.set { $0.knowsFacts = false }
    for picture in pictures.prefix(2) { await show([picture], in: resolvers) }
    #expect(asked() == 1)
    #expect(await world.images.loadOutcome(Self.photo, .media, by: route) == .ready)
    #expect(world.server.asked == [Self.photo] && world.sites.asked.isEmpty && route.status.state == .works)

    world.server.set { ($0.knowsFacts, $0.mood, $0.now) = (true, .busy, $0.now + 3_601) }
    for picture in pictures { await show([picture], in: resolvers) }
    #expect(asked() == 2 && route.status.state == .works, "pictures find out for themselves")
    _ = await world.images.loadOutcome(pictures[0], .media, by: route)
    #expect(route.status.state == .fails)
    world.server.set { ($0.mood, $0.now) = (.well, $0.now + 301) }
    await show(pictures, in: resolvers)
    #expect(asked() == 2, "a picture tries first")
    _ = await world.images.loadOutcome(pictures[1], .media, by: route)
    world.server.set { $0.now += 301 }
    await show(pictures, in: resolvers)
    #expect(asked() == 3)
  }

  /// A copy brings the blurhash with the original's size, for the time when the picture is no longer on the device.
  @Test func aCopyBringsItsOwnFacts() async throws {
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let resolvers = list(try await world.openRoute())
    let stream = await resolvers.results()
    await resolvers.send(.window(visible: [.image(Self.photo, .media)], ahead: []))
    #expect(
      await ResolversShellTests.collect(stream, count: 2) == [
        .facts([Self.photo: try facts(2_000, 1_501, Self.hash)]), .image(Self.photo, .media),
      ])
  }
}
