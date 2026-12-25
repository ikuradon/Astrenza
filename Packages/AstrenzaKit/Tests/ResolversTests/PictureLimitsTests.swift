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
}
