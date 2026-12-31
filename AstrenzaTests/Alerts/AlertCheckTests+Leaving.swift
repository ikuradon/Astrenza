import FakeRelay
import NostrKit
import RelayPool
import Synchronization
import Testing

@testable import Astrenza

extension AlertCheckTests {
  /// iOS may wake the app for a look seconds after it was left, while its connections still stand: the look opens none
  /// beside them, and asks as soon as they close.
  @Test func aLookWaitsUntilTheConnectionsOfTheAppAreClosed() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let news = carol.sign(createdAt: now - 60, kind: 1, tags: [["p", alice.publicKey.hex]], content: "hello")
    let own = Self.relay("own", [news])
    let (network, app) = (AnsweringRelays([own]), LeavingApp())
    let backend = try backend(files, network, lifecycle: app)
    try add(alice, reading: [own], to: backend)
    let looking = Task { await look(backend) }
    await eventually { app.isFollowed }
    try await Task.sleep(for: .milliseconds(200))
    #expect(network.opened == [])
    app.go(.away)
    #expect(await looking.value.map(\.events) == [[news.id]])
  }
}

/// An app that was left a moment ago.
private final class LeavingApp: ApplicationLifecycleSource {
  private let follower = Mutex<AsyncStream<LifecycleChange>.Continuation?>(nil)

  var isFollowed: Bool { follower.withLock { $0 != nil } }

  func subscribe() -> LifecycleSubscription {
    let (changes, stream) = AsyncStream<LifecycleChange>.makeStream()
    follower.withLock { $0 = stream }
    return LifecycleSubscription(changes: changes) { LifecycleSnapshot(place: .leaving, after: 0) }
  }

  func go(_ place: AppPlace) { _ = follower.withLock { $0?.yield(LifecycleChange(number: 1, place: place)) } }
}
