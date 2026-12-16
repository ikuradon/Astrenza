import ResolverCore
import Testing

@testable import TimelineSources

/// The account's link memory (decision 0002, "Link previews"): it keeps at most `HomeLinkMemory.capacity` of each kind.
/// The lists the session builds from it are the app's `HomeLinkMemoryTests`.
@MainActor
struct HomeLinkMemoryTests {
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
