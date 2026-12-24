import Foundation
import HomeTimeline
import ResolverCore

/// The link pages read for an account and what was learned of pictures, their sizes and blurhashes (link preview and
/// media pictures), for every list of it (decision 0002, "Link previews" and "Content-sized rows"): a list built later (a
/// profile, Home rebuilt after a discovery swap or opened by the next launch) starts from them, so its cards and its
/// single pictures without `imeta dim` have their forms and aspects in their first measure instead of growing again, and
/// a picture another list loaded first still sizes its box. No timeline state: a cache like the picture cache, which
/// holds what the resolvers brought, the oldest out past the capacity of each kind. The app keeps a copy of it on the
/// disk (`Kept`).
@MainActor
public final class HomeLinkMemory {
  /// A page keeps at most a title and a description of 300 characters and an image URL of 2 KiB.
  nonisolated static let capacity = 1_000
  /// They are small, and a screen of media posts may learn a dozen.
  nonisolated static let sizeCapacity = 2_000
  /// Of a picture whose URL is longer nothing is kept: a page names no longer image URL
  /// (`LinkPreview.maximumImageURLLength`), and a post's media URL may be any length.
  nonisolated static let maximumURLLength = LinkPreview.maximumImageURLLength
  /// After a day a page is read again once its card is on screen: titles and pictures do change, though seldom.
  nonisolated static let secondsUntilOld: Int64 = 86_400

  private var pages = Remembered<Page>(capacity: capacity)
  private var pictures = Remembered<PictureFacts>(capacity: sizeCapacity)
  private let now: () -> Int64
  /// Hears that it learned something.
  public var changed: (@MainActor () -> Void)?

  private struct Page {
    let preview: LinkPreview?
    /// In Unix seconds.
    let readAt: Int64
  }

  public init(now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) }) {
    self.now = now
  }

  /// Keeps the pages and what `results` say of pictures. The newest counts: a list keeps the one it started with
  /// (`HomeMaterializer.apply(_:)`), the next one starts with what is true now.
  func record(_ results: [ResolveResult]) {
    var learned = false
    for result in results {
      switch result {
      case .preview(let url, let read):
        let known = pages[url]
        // A site that refuses this time (a check for robots, another network) does not take a good card away.
        let preview = read ?? known?.preview
        if let known, known.preview == preview, !isOld(known) { continue }
        pages.set(url, Page(preview: preview, readAt: now()))
        learned = true
      case .pictureSize(let url, let size): learned = learn([url: PictureFacts(size: size)]) || learned
      case .facts(let facts): learned = learn(facts) || learned
      default: continue
      }
    }
    if learned { changed?() }
  }

  /// Whether that is news. A picture that loads without a word of its blurhash keeps the one it had.
  private func learn(_ facts: [String: PictureFacts]) -> Bool {
    var learned = false
    for (url, said) in facts.sorted(by: { $0.key < $1.key }) where url.utf8.count <= Self.maximumURLLength {
      let known = pictures[url]
      let all = PictureFacts(size: said.size, blurhash: said.blurhash ?? known?.blurhash)
      guard all != known else { continue }
      pictures.set(url, all)
      learned = true
    }
    return learned
  }

  /// What it holds, as the results that brought it: the pages, then the pictures, each in the order learned.
  var known: [ResolveResult] {
    pages.entries.map { .preview($0.key, $0.value.preview) }
      + pictures.entries.map { url, facts in
        facts.blurhash == nil ? .pictureSize(url, facts.size) : .facts([url: facts])
      }
  }

  /// The jobs that read again the pages these posts' cards show, of those read too long ago. What they bring changes no
  /// card of this list.
  func pagesToReadAgain(for posts: [HomePost]) -> [ResolveJob] {
    posts.map { $0.repostedPost ?? $0 }.compactMap { post in
      guard !post.isCovered, post.mute == .none || post.mute == .revealed, let link = post.link, let page = pages[link],
        isOld(page)
      else { return nil }
      return .preview(link)
    }
  }

  /// Also one from the future: the device's clock was wrong then or is now. A damaged file can say any time.
  private func isOld(_ page: Page) -> Bool {
    let (age, overflow) = now().subtractingReportingOverflow(page.readAt)
    return overflow || !(0..<Self.secondsUntilOld).contains(age)
  }

  /// Values by URL in the order first learned; a newer value replaces an older one in place.
  private struct Remembered<Value> {
    let capacity: Int
    private var values: [String: Value] = [:]
    private var order: [String] = []

    init(capacity: Int) { self.capacity = capacity }

    subscript(url: String) -> Value? { values[url] }

    mutating func set(_ url: String, _ value: Value) {
      if values.updateValue(value, forKey: url) == nil { order.append(url) }
      if order.count > capacity { values[order.removeFirst()] = nil }
    }

    var entries: [(key: String, value: Value)] { order.compactMap { url in values[url].map { (url, $0) } } }
  }
}

// MARK: On the disk

extension HomeLinkMemory {
  /// What is kept of it for the next launch.
  public struct Kept: Codable, Sendable {
    /// A file of another version is not read.
    static let currentVersion = 1
    /// A page whose URL and texts together are longer is left out: a character can be any number of bytes, and the file
    /// is read at every launch.
    static let maximumPageLength = 8_192

    fileprivate var version = currentVersion
    fileprivate var pages: [KeptPage]
    fileprivate var sizes: [KeptSize]
  }

  public var kept: Kept {
    let pages = pages.entries.map { url, page in
      KeptPage(
        url: url, title: page.preview?.title, description: page.preview?.description, image: page.preview?.image,
        width: page.preview?.imageSize?.width, height: page.preview?.imageSize?.height,
        blurhash: page.preview?.imageBlurhash?.text, readAt: page.readAt)
    }
    return Kept(
      pages: pages.filter { $0.length <= Kept.maximumPageLength },
      sizes: pictures.entries.map { url, facts in
        KeptSize(url: url, width: facts.size.width, height: facts.size.height, blurhash: facts.blurhash?.text)
      })
  }

  /// Takes what an earlier launch kept, unless it learned something already.
  public func restore(_ kept: Kept) {
    guard kept.version == Kept.currentVersion, pages.entries.isEmpty, pictures.entries.isEmpty else { return }
    for page in kept.pages {
      let size = page.width.flatMap { width in page.height.flatMap { PictureSize(width: width, height: $0) } }
      let preview = LinkPreview(
        title: page.title, description: page.description, image: page.image, imageSize: size,
        imageBlurhash: page.blurhash.flatMap(Blurhash.init))
      pages.set(page.url, Page(preview: preview.isEmpty ? nil : preview, readAt: page.readAt))
    }
    for size in kept.sizes {
      guard let known = PictureSize(width: size.width, height: size.height) else { continue }
      pictures.set(size.url, PictureFacts(size: known, blurhash: size.blurhash.flatMap(Blurhash.init)))
    }
  }
}

private struct KeptPage: Codable {
  let url: String
  let title: String?
  let description: String?
  let image: String?
  let width: Int?
  let height: Int?
  let blurhash: String?
  let readAt: Int64

  var length: Int { [url, title, description, image].reduce(0) { $0 + ($1?.utf8.count ?? 0) } }
}

private struct KeptSize: Codable {
  let url: String
  let width: Int
  let height: Int
  let blurhash: String?
}
