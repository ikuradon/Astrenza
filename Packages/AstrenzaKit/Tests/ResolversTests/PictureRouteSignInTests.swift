import AccountKeys
import Foundation
import MediaServerCore
import NostrCrypto
import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import Resolvers

/// The sign-in with a picture server (docs/decisions/0010).
@Suite(.hangCap)
struct PictureRouteSignInTests {
  static func address(_ text: String = FakeMediaServer.address) throws -> MediaServerAddress {
    try #require(MediaServerAddress(text))
  }

  /// A route of the world's account, signed in as a user does it: the address, then the tap that asks the signer.
  static func signedIn(_ world: MediaWorld, _ network: PictureNetwork = .wifi) async throws -> PictureRoute {
    let person = world.signer.publicKey
    world.server.set { $0.allowed = [person] }
    let route = world.route(network)
    guard case .answered(let before) = try await route.connect(to: address()) else { return route }
    #expect(!before.isAllowed && before.person == route.phone, "the server learns the account by the tap alone")
    let grant = try await world.signer.sign(try #require(route.grantDraft()))
    guard case .answered(let after) = try await route.signIn(with: grant) else { return route }
    #expect(after.isAllowed && after.person == person)
    return route
  }

  /// Whatever loads, fails, expires or starts again: the account signed once.
  @Test func theAccountSignsOnceAndNeverAgain() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    var route = try await Self.signedIn(world)
    #expect(world.signer.asked == 1)
    let pictures = try world.add(12)
    world.server.forget()
    func load(_ index: Int) async { _ = await world.images.loadOutcome(pictures[index], .media, by: route) }
    await load(0)
    // Days of passes, each signed by the phone's key.
    for day in 1...3 {
      world.server.set { $0.now += 24 * 3_600 }
      await load(day)
    }
    #expect(world.server.asked.count == 4 && world.sites.asked.isEmpty)
    #expect(world.server.state.withLock { $0.passes.count } == 4)
    // The app starts again.
    let settings = route.settings
    route.close()
    route = world.route(settings: settings)
    await load(4)
    #expect(world.server.asked.count == 5 && world.sites.asked.isEmpty)
    // Down, in trouble, replaced, and at last the account is off the list.
    for (index, mood) in [FakeMediaServer.Mood.silent, .busy, .replaced].enumerated() {
      world.server.set { ($0.mood, $0.now) = (mood, $0.now + 3_600) }
      await load(5 + index)
    }
    world.server.set { ($0.mood, $0.allowed, $0.now) = (.well, [], $0.now + 3_600) }
    for index in 8..<12 { await load(index) }
    #expect(route.status.state == .refuses(.notAllowed))
    #expect(world.server.asked.count == 9, "asked once more, not for every picture")
    #expect(world.sites.asked.count == 7, "loading goes on as when the server fails")
    #expect(world.signer.asked == 1)
  }

  /// An open server, or one that lists the phone, needs no signature and never learns the account.
  @Test func aServerThatTakesThePhoneIsUsedWithoutTheAccount() async throws {
    let world = try MediaWorld()
    let route = world.route()
    _ = try await route.connect(to: Self.address())
    #expect(route.status.state == .refuses(.notAllowed))
    let phone = try #require(route.phone)
    world.server.set { $0.allowed = [phone] }
    guard case .answered(let status) = await route.check() else {
      Issue.record("no answer")
      return
    }
    #expect(status.isAllowed && status.person == phone && route.status.state == .works)
    #expect(world.server.state.withLock { Set($0.persons) } == [phone] && world.signer.asked == 0)
  }

  /// A phone whose clock is wrong: one new pass with the server's time, for the grant too.
  @Test func aWrongClockCostsOneMoreRequest() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    world.server.set { $0.phoneAhead = 3 * 24 * 3_600 }
    let route = try await Self.signedIn(world)
    #expect(world.server.asked.count == 3, "refused, asked again, and once with the grant")
    #expect(route.grantDraft()?.createdAt == world.server.state.withLock { $0.now })
    #expect(await world.images.loadOutcome(MediaWorld.photo, .media, by: route) == .ready)
    #expect(world.sites.asked.isEmpty)
  }

  /// What is no picture server is not taken, and a working one stays.
  @Test func anAddressThatIsNoPictureServerChangesNothing() async throws {
    let world = try MediaWorld()
    world.server.set { $0.mood = .replaced }
    let route = world.route()
    #expect(try await route.connect(to: Self.address()) == .notAPictureServer)
    world.server.set { $0.mood = .silent }
    #expect(try await route.connect(to: Self.address()) == .unavailable)
    #expect(route.status.server == nil && world.store.signIn(for: world.signer.publicKey) == nil)
    #expect(route.status.loading.byItself == [.site])
  }

  /// Two accounts of one phone: each has a key of its own, and a picture goes out with the sign-in of the account that
  /// shows it, also once the other is on the screen.
  @Test func eachAccountAsksWithItsOwnSignIn() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let first = try await Self.signedIn(world)
    let other = PictureRoute(
      account: TestSigner(label: "media-other").publicKey, settings: MediaServerSettings(), network: .wifi,
      store: world.store, environment: world.server.environment)
    _ = try await other.connect(to: Self.address())
    let phone = try #require(other.phone)
    #expect(first.phone != phone)
    world.server.set { $0.allowed.insert(phone) }
    _ = await other.check()
    let pictures = try world.add(2)
    world.server.forget()
    #expect(await world.images.loadOutcome(pictures[0], .media, by: first) == .ready)
    #expect(await world.images.loadOutcome(pictures[1], .media, by: other) == .ready)
    #expect(world.server.state.withLock { $0.persons } == [world.signer.publicKey, phone])
    #expect(world.sites.asked.isEmpty)
    // One leaves the server: the other's sign-in stays.
    try other.disconnect()
    #expect(world.store.signIn(for: world.signer.publicKey)?.phone == first.phone)
  }

  @Test func disconnectingForgetsTheKeyAndAsksTheServerNothingMore() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await Self.signedIn(world)
    let (draft, phone) = (try #require(route.grantDraft()), try #require(route.phone))
    try route.disconnect()
    #expect(world.store.signIn(for: world.signer.publicKey) == nil && route.settings.server == nil)
    world.server.forget()
    #expect(await world.images.loadOutcome(MediaWorld.photo, .media, by: route) == .ready)
    #expect(world.server.asked.isEmpty && world.sites.asked == [MediaWorld.photo])
    // Connected again it is another key, and a grant a slow signer brings for the old one is not kept.
    _ = try await route.connect(to: Self.address())
    #expect(route.phone != phone)
    let late = try await world.signer.sign(draft)
    #expect(try await route.signIn(with: late) == nil)
    #expect(world.store.signIn(for: world.signer.publicKey)?.grant == nil)
  }

  /// The app was deleted and installed again, and the Keychain kept the sign-in. The server may know the phone's key; the
  /// account's name waits for a tap again, also when the server takes the old grant no longer.
  @Test func whatADeletedAppLeftNamesNoAccount() async throws {
    let world = try MediaWorld()
    let before = try await Self.signedIn(world)
    let phone = try #require(before.phone)
    before.close()
    world.server.forget()
    let route = world.route()
    guard case .answered(let status) = try await route.connect(to: Self.address()) else {
      Issue.record("no answer")
      return
    }
    #expect(!status.isAllowed && world.server.state.withLock { $0.persons } == [phone])
    #expect(world.store.signIn(for: world.signer.publicKey)?.grant == nil && world.signer.asked == 1)
  }

  /// The account was removed while the server was asked: nothing is kept for it. Its list is on the screen a moment
  /// longer, and no site hears of that.
  @Test func aClosedRouteKeepsNothingAndTellsNobody() async throws {
    let world = try MediaWorld()
    defer { try? FileManager.default.removeItem(at: world.directory) }
    let route = try await world.openRoute()
    world.store.remove(for: world.signer.publicKey)
    route.close()
    world.server.forget()
    #expect(try await route.connect(to: Self.address()) == .unavailable && world.server.asked.isEmpty)
    for tapped in [false, true] {
      #expect(await world.images.loadOutcome(MediaWorld.photo, .media, by: route, tapped: tapped) == .notCached)
    }
    #expect(world.server.asked.isEmpty && world.sites.asked.isEmpty)
    route.open()
    #expect(world.store.signIn(for: world.signer.publicKey) == nil && route.phone == nil)
    var told = 0
    for await _ in route.statuses() { told += 1 }
    #expect(told == 1)
  }

  /// A launch on a locked device: the Keychain says nothing yet, so pictures go on as when the server fails, and the
  /// key is the same once it can be read.
  @Test func aKeychainThatCannotBeReadYetLosesNoSignIn() async throws {
    let world = try MediaWorld()
    let route = try await Self.signedIn(world)
    let locked = LockedStore(world.store)
    let launched = PictureRoute(
      account: world.signer.publicKey, settings: route.settings, network: .mobileData, store: locked,
      environment: world.server.environment)
    #expect(launched.status.state == .fails && launched.phone == nil && launched.status.server != nil)
    locked.unlock()
    launched.open()
    #expect(launched.phone == route.phone && launched.status.state == .unknown)
  }
}
