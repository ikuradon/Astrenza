import AstrenzaCore
import Foundation
import ResolverCore
import Synchronization
import Testing

@testable import Resolvers

/// Pictures of rows that went by (decision 0002, "Scheduling"), in the resolver shell.
extension ResolversShellTests {
  /// Four downloads that never end hold the four places. The row where the list stops gets its picture all the same, and
  /// a picture that was ended loads when its row is wanted again: it did not fail.
  @Test func aPictureOfARowThatWentByEndsForOneThatIsWanted() async throws {
    let picture = try png(width: 40, height: 40)
    let stalls = Mutex(true)
    let asked = Mutex<[String]>([])
    let images = ImageCache(pixelSizes: ImageCacheTests.sizes, directory: nil) { url, _ in
      asked.withLock { $0.append(url.lastPathComponent) }
      if url.lastPathComponent.hasPrefix("past"), stalls.withLock({ $0 }) {
        try? await Task.sleep(for: .seconds(3_600))
        return ImageCache.Download.failed
      }
      return .bytes(picture)
    }
    var environment = Self.environment(nip05: TableNIP05([:]), downloads: FakeDownloads())
    environment.images = images
    let resolvers = Resolvers(environment: environment)
    let stream = await resolvers.results()
    let past = (1...4).map { ResolveJob.image("https://img.example.com/past\($0).png", .avatar) }
    let landing = ResolveJob.image("https://img.example.com/landing.png", .avatar)
    await resolvers.send(.window(visible: past, ahead: []))
    await resolvers.send(.moving(true))
    await resolvers.send(.window(visible: [landing], ahead: []))
    #expect(await Self.collect(stream, count: 1) == [.image("https://img.example.com/landing.png", .avatar)])
    #expect(await resolvers.scheduler.failedUntil.isEmpty)

    stalls.withLock { $0 = false }
    await resolvers.send(.window(visible: [past[0]], ahead: []))
    #expect(await Self.collect(stream, count: 1) == [.image("https://img.example.com/past1.png", .avatar)])
    #expect(asked.withLock { $0.contains("landing.png") })
  }
}
