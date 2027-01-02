import Foundation
import Testing

@testable import Resolvers

/// How long pictures stay on the disk (docs/spec.md, "Storage").
struct PictureLimitsTests {
  /// Shown last longer ago than the limit: gone, however much room there is. One used since stays.
  @Test func aPictureNotShownForLongerThanTheLimitGoes() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "PictureLimitsTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let disk = ImageDiskCache(
      directory: directory, limits: PictureLimits(capacity: 1000, maximumAge: .seconds(30 * 86_400)))
    for number in 1...3 { await disk.store(Data(count: 100), for: "https://img.example.com/\(number)") }
    for (number, days) in [(1, 31.0), (2, 29), (3, 31)] {
      try FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(-days * 86_400)],
        ofItemAtPath: directory.appending(path: ImageDiskCache.fileName("https://img.example.com/\(number)")).path)
    }
    // Shown again: the days count anew.
    _ = await disk.data(for: "https://img.example.com/3")
    await disk.trim(now: Date())
    #expect(await disk.data(for: "https://img.example.com/1") == nil)
    #expect(await disk.data(for: "https://img.example.com/2") != nil)
    #expect(await disk.data(for: "https://img.example.com/3") != nil)
    #expect(await disk.size() == 200)
    // A smaller limit counts at once, and every picture can go.
    await disk.setLimits(PictureLimits(capacity: 150))
    #expect(await disk.size() == 100)
    await disk.clear()
    #expect(await disk.size() == 0)
    await disk.store(Data(count: 100), for: "https://img.example.com/4")
    #expect(await disk.size() == 100)
  }

  /// A row draws a picture that is in memory without its file, which would go as one nobody saw. It counts as shown, and
  /// once a day is enough: every row that is drawn asks for it.
  @Test(.hangCap) func aPictureShownFromMemoryCountsAsShown() async throws {
    let directory = scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (picture, url) = (try png(width: 40, height: 40), "https://img.example.com/1")
    let cache = ImageCache(
      pixelSizes: [.avatar: 20], directory: directory,
      limits: PictureLimits(capacity: 1 << 20, maximumAge: .seconds(30 * 86_400))
    ) { _, _ in picture }
    #expect(await cache.load(url, .avatar))
    let file = directory.appending(path: ImageDiskCache.fileName(url)).path
    func markedAt() throws -> Date? {
      try FileManager.default.attributesOfItem(atPath: file)[.modificationDate] as? Date
    }
    func isMarked(_ time: Date) throws -> Bool { try markedAt().map { abs($0.timeIntervalSince(time)) < 1 } == true }
    // The app runs on for weeks, and the picture never leaves its memory.
    let later = Date().addingTimeInterval(40 * 86_400)
    #expect(cache.image(.picture(url, .avatar), now: later) != nil)
    while try !isMarked(later) { try await Task.sleep(for: .milliseconds(5)) }
    #expect(cache.image(.picture(url, .avatar), now: later.addingTimeInterval(3_600)) != nil)
    try await Task.sleep(for: .milliseconds(100))
    #expect(try isMarked(later), "written again the same day")
    await cache.disk?.trim(now: later.addingTimeInterval(86_400))
    #expect(await cache.disk?.holds(url) == true)
  }
}
