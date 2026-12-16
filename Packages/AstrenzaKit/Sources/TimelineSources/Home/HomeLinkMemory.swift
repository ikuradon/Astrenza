import ResolverCore

/// The link pages read and the pictures' sizes learned while an account is shown (link preview and media pictures), for
/// every list of it (decision 0002, "Link previews" and "Content-sized rows"): a list built later (a profile, Home
/// rebuilt after a discovery swap) starts from them, so its cards and its single pictures without `imeta dim` have
/// their forms and aspects in their first measure instead of growing again, and a picture another list loaded first
/// still sizes its box. Memory only, like the picture cache, and no timeline state: it holds what the resolvers
/// brought, as they brought it, the oldest out past the capacity of each kind.
@MainActor
public final class HomeLinkMemory {
  /// A page keeps at most a title and a description of 300 characters and an image URL of 2 KiB.
  nonisolated static let capacity = 1_000
  /// Sizes are small, and a screen of media posts may learn a dozen.
  nonisolated static let sizeCapacity = 2_000
  /// A size of a picture whose URL is longer is not kept: a page names no longer image URL
  /// (`LinkPreview.maximumImageURLLength`), and a post's media URL may be any length.
  nonisolated static let maximumURLLength = LinkPreview.maximumImageURLLength

  private var pages = Remembered<LinkPreview?>(capacity: capacity)
  private var sizes = Remembered<PictureSize>(capacity: sizeCapacity)

  public init() {}

  /// Keeps the pages and picture sizes among `results`.
  func record(_ results: [ResolveResult]) {
    for result in results {
      switch result {
      case .preview(let url, let preview): pages.set(url, preview)
      case .pictureSize(let url, let size) where url.utf8.count <= Self.maximumURLLength: sizes.set(url, size)
      default: continue
      }
    }
  }

  /// What it holds, as the results that brought it: the pages, then the sizes, each in the order learned.
  var known: [ResolveResult] {
    pages.entries.map { .preview($0.key, $0.value) } + sizes.entries.map { .pictureSize($0.key, $0.value) }
  }

  /// Values by URL in the order first learned; a newer value replaces an older one in place.
  private struct Remembered<Value> {
    let capacity: Int
    private var values: [String: Value] = [:]
    private var order: [String] = []

    init(capacity: Int) { self.capacity = capacity }

    mutating func set(_ url: String, _ value: Value) {
      if values.updateValue(value, forKey: url) == nil { order.append(url) }
      if order.count > capacity { values[order.removeFirst()] = nil }
    }

    var entries: [(key: String, value: Value)] { order.compactMap { url in values[url].map { (url, $0) } } }
  }
}
