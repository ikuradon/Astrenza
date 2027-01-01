import Foundation
import HomeTimeline
import NostrKit
import ResolverCore

/// The link pages read for an account and what was learned of pictures, their sizes and blurhashes (link preview and
/// media pictures), for every list of it (decision 0002, "Link previews" and "Content-sized rows"): a list built later (a
/// profile, Home rebuilt after a discovery swap or opened by the next launch) starts from them, so its cards and its
/// single pictures without `imeta dim` have their forms and aspects in their first measure instead of growing again, and
/// a picture another list loaded first still sizes its box. So are the answers to whether a NIP-05 address names its
/// writer's key, for the mark beside it, and when a relay last answered about somebody's profile, which the store does
/// not say. No timeline state: a cache like the picture cache, which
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
  /// One for each writer with an address, and small.
  nonisolated static let addressCapacity = 2_000
  /// An address that names its writer seldom stops to; one that does not may only be new.
  nonisolated static let secondsUntilAskedAgain: [NIP05Verdict: Int64] = [.verified: 7 * 86_400, .notVerified: 86_400]

  /// One for each person whose posts were on the screen, and small.
  nonisolated static let profileCapacity = 2_000
  /// A stored profile is asked for again after a day, and on mobile data after a week: few people change theirs.
  nonisolated static let secondsUntilProfileIsOld: Int64 = 86_400
  nonisolated static let secondsUntilProfileIsOldOnMobileData: Int64 = 7 * 86_400

  private var pages = Remembered<Page>(capacity: capacity)
  private var pictures = Remembered<PictureFacts>(capacity: sizeCapacity)
  private var addresses = Remembered<Address>(capacity: addressCapacity)
  /// When a relay last answered about each person's profile, in Unix seconds.
  private var profiles = Remembered<Int64>(capacity: profileCapacity)
  /// The lists say so when they hear it.
  var isOnMobileData = false
  private let now: () -> Int64
  /// Hears that it learned something.
  public var changed: (@MainActor () -> Void)?

  private struct Page {
    let preview: LinkPreview?
    /// In Unix seconds.
    let readAt: Int64
  }

  private struct Address {
    let author: PublicKey
    let address: NIP05Address
    let verdict: NIP05Verdict
    /// In Unix seconds.
    let askedAt: Int64

    var key: String { Self.key(author, address) }
    static func key(_ author: PublicKey, _ address: NIP05Address) -> String { "\(author.hex) \(address)" }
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
      case .nip05(let author, let address, let verdict):
        let answer = Address(author: author, address: address, verdict: verdict, askedAt: now())
        if let known = addresses[answer.key], known.verdict == verdict, !isOld(known) { continue }
        addresses.set(answer.key, answer)
        learned = true
      case .profilesAsked(let people): learned = learn(asked: people) || learned
      default: continue
      }
    }
    if learned { changed?() }
  }

  private func learn(asked people: Set<PublicKey>) -> Bool {
    for person in people { profiles.set(person.hex, now()) }
    return !people.isEmpty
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

  /// What it holds, as the results that brought it: the pages, the pictures, then the addresses, each in the order
  /// learned.
  var known: [ResolveResult] {
    pages.entries.map { .preview($0.key, $0.value.preview) }
      + pictures.entries.map { url, facts in
        facts.blurhash == nil ? .pictureSize(url, facts.size) : .facts([url: facts])
      }
      + addresses.entries.map { .nip05($0.value.author, $0.value.address, $0.value.verdict) }
  }

  /// A relay answered about their profiles, whatever it said.
  public func profilesAnswered(of people: Set<PublicKey>) {
    if !people.isEmpty { record([.profilesAsked(people)]) }
  }

  /// The jobs that ask again what was learned too long ago of what these posts show, but not for `person`'s profile.
  func jobsToAskAgain(for posts: [HomePost], but person: PublicKey? = nil) -> [ResolveJob] {
    pagesToReadAgain(for: posts) + profilesToAskAgain(for: posts, but: person)
      + posts.map { $0.repostedPost ?? $0 }.compactMap { post in
        // Only a row that shows the address asks for it (`HomePost.resolveJobs`).
        guard post.activity == nil, post.mute == .none || post.mute == .revealed else { return nil }
        return post.profile?.nip05.flatMap { addressToAskAgain(post.author, $0) }
      }
  }

  /// The job that asks `address` again, once its answer is old. Until the new one is there, the old one shows.
  func addressToAskAgain(_ author: PublicKey, _ address: NIP05Address) -> ResolveJob? {
    guard let known = addresses[Address.key(author, address)], isOld(known) else { return nil }
    return .nip05(author, address: address)
  }

  /// The job of each person whose post shows here, a repost's and a quote's included, and whose stored profile is old:
  /// also when it is not known how old.
  private func profilesToAskAgain(for posts: [HomePost], but person: PublicKey?) -> [ResolveJob] {
    let lasts = isOnMobileData ? Self.secondsUntilProfileIsOldOnMobileData : Self.secondsUntilProfileIsOld
    return posts.filter { $0.mute == .none || $0.mute == .revealed }
      .flatMap { $0.people + [$0.quotedPost, $0.repostedPost, $0.repostedPost?.quotedPost].compactMap(\.self) }
      .filter { post in
        post.author != person && post.profile != nil
          && profiles[post.author.hex].map { isOld($0, after: lasts) } ?? true
      }
      .map { .freshProfile($0.author) }
  }

  /// The jobs that read again the pages these posts' cards show, of those read too long ago. What they bring changes no
  /// card of this list.
  private func pagesToReadAgain(for posts: [HomePost]) -> [ResolveJob] {
    posts.map { $0.repostedPost ?? $0 }.compactMap { post in
      guard !post.isCovered, post.mute == .none || post.mute == .revealed, let link = post.link, let page = pages[link],
        isOld(page)
      else { return nil }
      return .preview(link)
    }
  }

  private func isOld(_ page: Page) -> Bool { isOld(page.readAt, after: Self.secondsUntilOld) }

  private func isOld(_ address: Address) -> Bool {
    isOld(address.askedAt, after: Self.secondsUntilAskedAgain[address.verdict] ?? 0)
  }

  /// Also one from the future: the device's clock was wrong then or is now. A damaged file can say any time.
  private func isOld(_ learnedAt: Int64, after seconds: Int64) -> Bool {
    let (age, overflow) = now().subtractingReportingOverflow(learnedAt)
    return overflow || !(0..<seconds).contains(age)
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
    /// 1: pages in every encoding are read. A file written before took all for UTF-8 and has none.
    fileprivate var pageReader: Int? = 1
    fileprivate var pages: [KeptPage]
    fileprivate var sizes: [KeptSize]
    /// A file written before there were any has none.
    fileprivate var addresses: [KeptAddress]?
    fileprivate var profiles: [KeptProfile]?
  }

  public var kept: Kept {
    let pages = pages.entries.map { url, page in
      KeptPage(
        url: url, title: page.preview?.title, description: page.preview?.description, image: page.preview?.image,
        width: page.preview?.imageSize?.width, height: page.preview?.imageSize?.height,
        blurhash: page.preview?.imageBlurhash?.text, published: page.preview?.published, readAt: page.readAt)
    }
    return Kept(
      pages: pages.filter { $0.length <= Kept.maximumPageLength },
      sizes: pictures.entries.map { url, facts in
        KeptSize(url: url, width: facts.size.width, height: facts.size.height, blurhash: facts.blurhash?.text)
      },
      addresses: addresses.entries.map { _, known in
        KeptAddress(
          author: known.author.hex, address: "\(known.address)", isNamed: known.verdict == .verified,
          askedAt: known.askedAt)
      },
      profiles: profiles.entries.map { KeptProfile(person: $0.key, askedAt: $0.value) })
  }

  /// Takes what an earlier launch kept, unless it learned something already.
  public func restore(_ kept: Kept) {
    guard kept.version == Kept.currentVersion, pages.entries.isEmpty, pictures.entries.isEmpty,
      addresses.entries.isEmpty
    else { return }
    // Without the garbled ones of a reader before, which are asked for again; one that is garbled now is so on its site.
    for page in kept.pages where kept.pageReader != nil || !page.isGarbled {
      let size = page.width.flatMap { width in page.height.flatMap { PictureSize(width: width, height: $0) } }
      let preview = LinkPreview(
        title: page.title, description: page.description, image: page.image, imageSize: size,
        imageBlurhash: page.blurhash.flatMap(Blurhash.init), published: page.published)
      pages.set(page.url, Page(preview: preview.isEmpty ? nil : preview, readAt: page.readAt))
    }
    for size in kept.sizes {
      guard let known = PictureSize(width: size.width, height: size.height) else { continue }
      pictures.set(size.url, PictureFacts(size: known, blurhash: size.blurhash.flatMap(Blurhash.init)))
    }
    for entry in kept.addresses ?? [] {
      guard let author = PublicKey(hex: entry.author), let address = NIP05Address(entry.address) else { continue }
      let known = Address(
        author: author, address: address, verdict: entry.isNamed ? .verified : .notVerified, askedAt: entry.askedAt)
      addresses.set(known.key, known)
    }
    for entry in kept.profiles ?? [] { profiles.set(entry.person, entry.askedAt) }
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
  /// A page read before the app looked for it has none.
  let published: Int64?
  let readAt: Int64

  /// It holds what was no UTF-8, or the escapes of ISO-2022-JP.
  var isGarbled: Bool {
    [title, description].contains { $0?.unicodeScalars.contains { $0 == "\u{FFFD}" || $0 == "\u{1B}" } ?? false }
  }

  var length: Int { [url, title, description, image].reduce(0) { $0 + ($1?.utf8.count ?? 0) } }
}

private struct KeptSize: Codable {
  let url: String
  let width: Int
  let height: Int
  let blurhash: String?
}

private struct KeptProfile: Codable {
  let person: String
  let askedAt: Int64
}

private struct KeptAddress: Codable {
  let author: String
  let address: String
  let isNamed: Bool
  let askedAt: Int64
}
