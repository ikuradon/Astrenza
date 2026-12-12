import NostrKit
import ResolverCore

/// What the resolvers brought for a home row (decision 0002, "Resolvers"). Content only: every part it changes draws in
/// a box reserved from the row's first frame, so no result changes the row's height.
public struct HomeResolved: Hashable, Sendable {
  /// The badge verdict for the author's current NIP-05 address; `nil` until it is known.
  public var nip05: NIP05Verdict?
  /// The link card's page was read: `linkPreview` is what it names (`nil`: nothing, the card keeps the URL).
  public var linkRead = false
  public var linkPreview: LinkPreview?
  /// Counts the pictures of the row that became ready in the image cache, so the row draws again; the row reads the
  /// pictures from the cache, which may evict them (then they load again and count again).
  public var picturesReady = 0

  public init() {}
}

/// A run of a text with custom emoji (NIP-30): plain text, or an emoji drawn as a picture the size of a glyph.
public enum HomeTextRun: Hashable, Sendable {
  case text(String)
  case emoji(shortcode: String, url: String)
}

public enum HomeEmojiText {
  /// Emoji drawn in one text, at most: a row draws its text as one paragraph of runs, and an author can repeat a
  /// shortcode thousands of times.
  public static let maximumDrawn = 50
  /// Different emoji drawn in one text, at most: each is a picture to download, and an author can tag thousands.
  public static let maximumDistinct = 20

  /// `text` split into runs: each `:shortcode:` whose shortcode `emoji` names becomes an emoji run, the first
  /// `maximumDrawn` of them, of the first `maximumDistinct` shortcodes; anything else (unknown shortcodes, stray
  /// colons, the shortcodes past a limit) stays text.
  public static func runs(_ text: String, emoji: [String: String]) -> [HomeTextRun] {
    guard !emoji.isEmpty, text.contains(":") else { return text.isEmpty ? [] : [.text(text)] }
    var runs: [HomeTextRun] = []
    var plain = ""
    var drawn = 0
    var distinct = Set<String>()
    var rest = text[...]
    while drawn < maximumDrawn, let colon = rest.firstIndex(of: ":") {
      let afterColon = rest.index(after: colon)
      let candidate = rest[afterColon...].prefix { $0 != ":" && CustomEmoji.isValidShortcode(String($0)) }
      let close = candidate.endIndex
      let shortcode = String(candidate)
      if !candidate.isEmpty, close < rest.endIndex, rest[close] == ":", let url = emoji[shortcode],
        distinct.contains(shortcode) || distinct.count < maximumDistinct
      {
        distinct.insert(shortcode)
        plain += rest[..<colon]
        if !plain.isEmpty { runs.append(.text(plain)) }
        plain = ""
        runs.append(.emoji(shortcode: shortcode, url: url))
        drawn += 1
        rest = rest[rest.index(after: close)...]
      } else {
        plain += rest[...colon]
        rest = rest[afterColon...]
      }
    }
    plain += rest
    if !plain.isEmpty { runs.append(.text(plain)) }
    return runs
  }

  /// The part of `emoji` that `text` draws (`runs`), at most `maximumDistinct` entries whatever the event tagged. The
  /// runs of `text` are the same with it as with all of `emoji`.
  public static func drawn(in text: String, emoji: [String: String]) -> [String: String] {
    guard !emoji.isEmpty else { return [:] }
    return Dictionary(used(in: text, emoji: emoji).map { ($0.shortcode, $0.url) }) { first, _ in first }
  }

  /// The emoji of `text` that `emoji` names, in order, each once.
  public static func used(in text: String, emoji: [String: String]) -> [(shortcode: String, url: String)] {
    var seen = Set<String>()
    return runs(text, emoji: emoji).compactMap { run in
      guard case .emoji(let shortcode, let url) = run, seen.insert(shortcode).inserted else { return nil }
      return (shortcode, url)
    }
  }
}

extension HomeEmojiText {
  /// The emoji of `text` that a tap on it asks for in mobile data mode (R7), where only the cache serves them before
  /// one: those that may be asked for at all and are not ready. None: the text offers no button.
  public static func waitingForTap(
    _ text: String, emoji: [String: String], ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool
  ) -> [ResolveJob] {
    used(in: text, emoji: emoji).map(\.url).filter { loadable($0) && !ready($0, .emoji) }.map { .image($0, .emoji) }
  }
}

extension HomeProfile {
  /// The pictures that a tap on the avatar asks for in mobile data mode (R7), where only the cache serves them before
  /// one: the avatar and the name's emoji, those that may be asked for at all and are not ready. None: the avatar
  /// offers no button.
  public func waitingForTap(ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool) -> [ResolveJob] {
    var jobs: [ResolveJob] = []
    if let picture, loadable(picture), !ready(picture, .avatar) { jobs.append(.image(picture, .avatar)) }
    return jobs + HomeEmojiText.waitingForTap(name ?? "", emoji: emoji, ready: ready, loadable: loadable)
  }
}

extension HomeMedia {
  /// The picture use of a post's media of `count` items: one box, or the cells of a grid.
  public static func use(count: Int) -> ImageUse { count == 1 ? .media : .mediaCell }

  /// The pictures a tap on the media box's load button asks for in mobile data mode: those of its cells (no video, four
  /// at most) that may be asked for at all and are not ready. None: the box offers no button.
  public static func waitingForTap(
    _ media: [HomeMedia], ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool
  ) -> [ResolveJob] {
    let use = use(count: media.count)
    return media.prefix(4).filter { !$0.isVideo && loadable($0.url) && !ready($0.url, use) }.map { .image($0.url, use) }
  }
}

extension HomePost {
  /// The pictures a tap on the avatar's load button asks for in mobile data mode (R7): the avatar and the name's emoji,
  /// and the emoji of the text the row draws (none under a content warning's cover or in a repost card), each once.
  /// The text has no button of its own, so the avatar's loads it too. None: the avatar offers no button.
  public func waitingForAvatarTap(ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool) -> [ResolveJob] {
    var jobs = profile?.waitingForTap(ready: ready, loadable: loadable) ?? []
    if case .repost = body { return jobs }
    guard contentWarning == nil else { return jobs }
    for job in HomeEmojiText.waitingForTap(text, emoji: emoji, ready: ready, loadable: loadable)
    where !jobs.contains(job) {
      jobs.append(job)
    }
    return jobs
  }

  /// The resolver jobs the row still needs, in the order the row shows their parts: the author's profile (and a
  /// repost card's author's), the badge, the avatar, the name's and the text's emoji, the media pictures, the link's
  /// preview and its picture (none of the body's under a content warning). `ready` says whether a picture is in the image cache's memory; `loadable` whether a URL
  /// may be asked for at all (HTTPS, a public host as written).
  public func resolveJobs(ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool) -> [ResolveJob] {
    func wanted(_ url: String, _ use: ImageUse) -> ResolveJob? {
      loadable(url) && !ready(url, use) ? .image(url, use) : nil
    }
    var jobs = profileJobs(wanted)
    // A post under a content warning draws only the cover: no text, media or link card to fill.
    guard contentWarning == nil else { return jobs }
    jobs += bodyJobs(wanted)
    if let link, !resolved.linkRead {
      if loadable(link) { jobs.append(.preview(link)) }
    } else if let image = resolved.linkPreview?.image, let job = wanted(image, .preview) {
      jobs.append(job)
    }
    return jobs
  }

  /// The author's profile, else its badge, avatar and name emoji.
  private func profileJobs(_ wanted: (String, ImageUse) -> ResolveJob?) -> [ResolveJob] {
    guard let profile else { return [.profile(author)] }
    var jobs: [ResolveJob] = []
    if let address = profile.nip05, resolved.nip05 == nil { jobs.append(.nip05(author, address: address)) }
    if let url = profile.picture, let job = wanted(url, .avatar) { jobs.append(job) }
    return jobs + Self.emojiURLs(in: profile.name ?? "", profile.emoji).compactMap { wanted($0, .emoji) }
  }

  /// A repost card's note's author's profile; the text's emoji and the media pictures (no video, four at most).
  private func bodyJobs(_ wanted: (String, ImageUse) -> ResolveJob?) -> [ResolveJob] {
    switch body {
    case .repost(_, _, let note):
      // A card without its note shows no author: a profile that arrived would have no note to reach.
      guard let note, note.profile == nil else { return [] }
      return [.profile(note.author)]
    case .media(let media):
      return Self.emojiURLs(in: text, emoji).compactMap { wanted($0, .emoji) }
        + media.prefix(4).filter { !$0.isVideo }.compactMap { wanted($0.url, HomeMedia.use(count: media.count)) }
    case .text:
      return Self.emojiURLs(in: text, emoji).compactMap { wanted($0, .emoji) }
    }
  }

  private static func emojiURLs(in text: String, _ emoji: [String: String]) -> [String] {
    HomeEmojiText.used(in: text, emoji: emoji).map(\.url)
  }

  /// Every picture URL the row may draw, for matching a picture that became ready: a few dozen at most, since the
  /// emoji are only those the name and the text draw.
  func pictureURLs() -> Set<String> {
    var urls = Set<String>()
    if let profile {
      if let picture = profile.picture { urls.insert(picture) }
      urls.formUnion(profile.emoji.values)
    }
    urls.formUnion(emoji.values)
    if case .media(let media) = body { urls.formUnion(media.map(\.url)) }
    if let image = resolved.linkPreview?.image { urls.insert(image) }
    return urls
  }
}

// MARK: Resolver results

extension HomeMaterializer {
  /// Applies what resolvers brought (decision 0002, "Resolvers"): a badge verdict to the author's posts while the
  /// address is still their profile's, a read page to the posts linking it, a ready picture to the posts that draw it.
  /// Returns the posts whose content changed, in timeline order; none changes height. Verdicts and pages are kept for
  /// posts accepted later.
  public mutating func apply(_ results: [ResolveResult]) -> [EventID] {
    var changed = Set<EventID>()
    for result in results {
      switch result {
      case .nip05(let author, let address, let verdict):
        nip05Verdicts[author] = (address, verdict)
        for (id, post) in posts where post.author == author && post.profile?.nip05 == address {
          guard post.resolved.nip05 != verdict else { continue }
          posts[id]?.resolved.nip05 = verdict
          changed.insert(id)
        }
      case .preview(let url, let preview):
        previews[url] = .some(preview)
        for (id, post) in posts where post.link == url && !post.resolved.linkRead {
          posts[id]?.resolved.linkRead = true
          posts[id]?.resolved.linkPreview = preview
          changed.insert(id)
        }
      case .image(let url, _):
        for (id, post) in posts where post.pictureURLs().contains(url) {
          posts[id]?.resolved.picturesReady += 1
          changed.insert(id)
        }
      }
    }
    return changed.filter { !isRemoved($0) }.sorted { lhs, rhs in
      (posts[lhs]?.order ?? HomeOrder(createdAt: .min, id: lhs))
        < (posts[rhs]?.order ?? HomeOrder(createdAt: .min, id: rhs))
    }
  }

  /// What resolvers brought before the post was accepted, or before its author's profile changed.
  func withKnownResults(_ post: HomePost) -> HomePost {
    var post = post
    if let address = post.profile?.nip05, let known = nip05Verdicts[post.author], known.address == address {
      post.resolved.nip05 = known.verdict
    } else {
      post.resolved.nip05 = nil
    }
    if let link = post.link, let read = previews[link] {
      post.resolved.linkRead = true
      post.resolved.linkPreview = read
    }
    return post
  }
}
