import ResolverCore
import Testing

@testable import TimelineSources

/// The account's link memory (decision 0002, "Link previews"): it keeps at most `HomeLinkMemory.capacity` pages and
/// `HomeLinkMemory.sizeCapacity` picture sizes. The lists the session builds from it are the app's
/// `HomeLinkMemoryTests`.
@MainActor
struct HomeLinkMemoryTests {
  /// Past the bound, the page and the size learned first go: each kind keeps the newest it learned up to its bound.
  @Test func theMemoryKeepsTheNewestPagesAndSizesUpToItsBound() throws {
    let links = HomeLinkMemory()
    let size = try #require(PictureSize(width: 2, height: 1))
    let count = HomeLinkMemory.capacity + 1
    let sizeCount = HomeLinkMemory.sizeCapacity + 1
    links.record((0..<count).map { .preview("https://example.com/\($0)", nil) })
    links.record((0..<sizeCount).map { .pictureSize("https://img.example.com/\($0).png", size) })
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
    #expect(sizes == (1..<sizeCount).map { "https://img.example.com/\($0).png" })
  }

  /// A size is kept for a media picture as for a link picture; one whose URL is longer than a page may name is not.
  @Test func aSizeOfALongURLIsNotKept() throws {
    let links = HomeLinkMemory()
    let size = try #require(PictureSize(width: 3, height: 2))
    let path = String(repeating: "a", count: HomeLinkMemory.maximumURLLength)
    let long = "https://media.example.com/\(path).jpg"
    let short = "https://media.example.com/a.jpg"
    links.record([.pictureSize(long, size), .pictureSize(short, size)])
    #expect(links.known == [.pictureSize(short, size)])
  }
}
