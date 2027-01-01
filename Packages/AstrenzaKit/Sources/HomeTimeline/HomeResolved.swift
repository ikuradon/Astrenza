import ContentParser
import NostrKit
import ResolverCore

/// What the resolvers brought for a home row (decision 0002, "Resolvers"). The link card sizes to its preview and its
/// picture, a single media picture without `imeta dim` to its picture, and a quote card's to it as well
/// (`HomeRowLayout`); every other part draws in a box reserved from the row's first frame.
public struct HomeResolved: Hashable, Sendable {
  /// Whether the server of the author's current NIP-05 address names their key; `nil` while that is not known.
  public var nip05: NIP05Verdict?
  /// The link card's page was read: `linkPreview` is what it names (`nil`: nothing, the card keeps the URL).
  public var linkRead = false
  public var linkPreview: LinkPreview?
  /// The size of the preview's picture as it loaded or as the preview server said it before, for a page that did not
  /// state it (`LinkPreview.imageSize`).
  public var linkPictureSize: PictureSize?
  /// The size of a single media picture, learned in the same ways, for an event whose `imeta dim` does not state it (the
  /// box sizes to it: `HomeMediaLayout`).
  public var mediaSize: PictureSize?
  /// The blurhashes, each with its picture's size, of the row's media and link pictures that came without one, by URL.
  public var pictures: [String: PictureFacts] = [:]
  /// Counts the pictures of the row that became ready in the image cache, so the row draws again; the row reads the
  /// pictures from the cache, which may evict them (then they load again and count again).
  public var picturesReady = 0

  public init() {}
}

extension ImageUse {
  /// What the picture of an emoji of this name is for. Somebody's picture is their avatar wherever it stands: it may be as
  /// large as one and is most often on the device already.
  public static func emoji(named shortcode: String) -> ImageUse {
    CustomEmoji.person(named: shortcode) == nil ? .emoji : .avatar
  }
}

extension CustomEmoji {
  public var use: ImageUse { .emoji(named: shortcode) }
}

public enum HomeEmojiText {
  /// Emoji drawn in one text, at most: a row draws its text as one paragraph of runs, and an author can repeat a
  /// shortcode thousands of times.
  public static let maximumDrawn = ContentLimits.standard.emojiDrawn
  /// Different emoji drawn in one text, at most: each is a picture to download, and an author can tag thousands.
  public static let maximumDistinct = ContentLimits.standard.emojiDistinct

  /// `text` split into runs by the shared parse (`NoteContent`): each emoji part becomes an emoji run, the first
  /// `maximumDrawn` of them, of the first `maximumDistinct` shortcodes; anything else (unknown shortcodes, stray
  /// colons, shortcodes inside a URL, the shortcodes past a limit) stays text.
  public static func runs(_ text: String, emoji: [String: String]) -> [HomeTextRun] {
    guard !emoji.isEmpty, text.contains(":") else { return text.isEmpty ? [] : [.text(text)] }
    let content = NoteContent(text, context: ContentContext(emoji: emoji))
    var runs: [HomeTextRun] = []
    var plain = ""
    for part in content.parts {
      if case .emoji(let shortcode, let url) = part.kind {
        if !plain.isEmpty { runs.append(.text(plain)) }
        plain = ""
        runs.append(.emoji(shortcode: shortcode, url: url))
      } else {
        plain += content[part]
      }
    }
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

  /// Their pictures, and what each is for.
  public static func pictures(in text: String, emoji: [String: String]) -> [(url: String, use: ImageUse)] {
    used(in: text, emoji: emoji).map { ($0.url, .emoji(named: $0.shortcode)) }
  }
}

extension HomeEmojiText {
  /// The emoji of `text` that a tap on it asks for in mobile data mode (R7), where only the cache serves them before
  /// one: those that may be asked for at all and are not ready. None: the text offers no button.
  public static func waitingForTap(
    _ text: String, emoji: [String: String], ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool
  ) -> [ResolveJob] {
    pictures(in: text, emoji: emoji).filter { loadable($0.url) && !ready($0.url, $0.use) }
      .map { .image($0.url, $0.use) }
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

  /// What a tap on this one loads, of what is `waiting` in its box: all of it when this one waits too. Nothing: the tap
  /// opens the viewer.
  public func loadedByTap(_ waiting: [ResolveJob], _ use: ImageUse) -> [ResolveJob] {
    waiting.contains(.image(url, use)) ? waiting : []
  }
}

extension HomePost {
  /// The pictures a tap on the avatar's load button asks for in mobile data mode (R7): the avatar and the name's emoji,
  /// and the emoji of the texts the row draws (none under a content warning's cover), each once. The text has no button
  /// of its own, so the avatar's loads it too. None: the avatar offers no button. A repost's are the reposter's (its
  /// strip's button); the post it draws has its own. One button loads all that a row of Mentions draws of its people.
  public func waitingForAvatarTap(ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool) -> [ResolveJob] {
    var jobs = profile?.waitingForTap(ready: ready, loadable: loadable) ?? []
    if case .repost = body { return jobs }
    if activity != nil { return waitingInCrowd(ready: ready, loadable: loadable) }
    // The reply line has no button of its own either.
    for text in [self, answered?.card.post].compactMap(\.self) where !text.isCovered {
      for job in HomeEmojiText.waitingForTap(text.text, emoji: text.emoji, ready: ready, loadable: loadable)
      where !jobs.contains(job) { jobs.append(job) }
    }
    return jobs
  }

  /// The resolver jobs the row still needs, in the order the row shows their parts: the author's profile, the check
  /// of their address, the avatar, the name's emoji, what a reply's line needs (also above a content warning's cover),
  /// the text's emoji, the media pictures (a single one without `imeta dim` also when ready, while its box knows no size
  /// for it), the link's preview and its picture (also when ready, while the card knows no size for it), the quote
  /// card's note or the jobs of the note it draws (none of the body's under a content warning). A repost's: its strip's
  /// (the reposter's profile, avatar and name emoji; the strip has no address), then the jobs of the post it draws, or
  /// while it draws none its target's lookup or the stored note's author. `ready` says whether a picture is in the image
  /// cache's memory; `loadable` whether a URL may be asked for at all (HTTPS, a public host as written). None for a muted
  /// post, until a tap shows it.
  public func resolveJobs(ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool) -> [ResolveJob] {
    guard mute == .none || mute == .revealed else { return [] }
    func wanted(_ url: String, _ use: ImageUse) -> ResolveJob? {
      loadable(url) && !ready(url, use) ? .image(url, use) : nil
    }
    if case .repost(_, _, let shown) = body {
      let jobs = profileJobs(wanted, address: false)
      guard let shown else { return jobs + cardJobs(wanted, loadable: loadable) }
      return jobs + shown.resolveJobs(ready: ready, loadable: loadable).filter { !jobs.contains($0) }
    }
    if case .activity = body { return activityJobs(wanted, loadable: loadable) }
    var jobs = profileJobs(wanted, address: true)
    // A post under a content warning draws only the cover: no text, media or link card to fill.
    let ownBody = isCovered ? [] : bodyJobs(wanted, loadable: loadable)
    jobs += answeredJobs(wanted).filter { !jobs.contains($0) && !ownBody.contains($0) } + ownBody
    guard !isCovered else { return jobs }
    if let link, !resolved.linkRead {
      if loadable(link) { jobs.append(.preview(link)) }
    } else if let preview = resolved.linkPreview, let image = preview.image, loadable(image),
      !ready(image, .preview) || (preview.imageSize == nil && resolved.linkPictureSize == nil)
    {
      // Also when the picture is ready but its size is not known to this list: its job announces the size again (a
      // list that started after another loaded the picture would otherwise keep the default aspect).
      jobs.append(.image(image, .preview))
    }
    let card = cardJobs(wanted, loadable: loadable)
    return jobs + card.filter { !jobs.contains($0) }
  }

  /// The card's: its note's lookup by id while the card shows none (loading, not found, failed: the scheduler holds a
  /// lookup that ended without it for its wait). Then a quote card's, while it draws its note: the jobs of the note's
  /// author line (the profile, else the avatar and the name's emoji; no address) and, unless its content warning covers
  /// it, of its text's emoji and media pictures. A repost's placeholder: the profile of the stored note's author (its
  /// title). A card without its note shows no author's name: a profile that arrived would have no note to reach, and
  /// the author a repost's tag names is untrusted. A quote's small card shows none either.
  func cardJobs(_ wanted: (String, ImageUse) -> ResolveJob?, loadable: (String) -> Bool) -> [ResolveJob] {
    guard let card, card.state != .muted, !card.isDimmed else { return [] }
    guard let note = card.note else { return [.note(card.name)] }
    if let quoted = card.post {
      let author = quoted.profileJobs(wanted, address: false)
      guard !quoted.isCovered(revealed: card.revealed) else { return author }
      return author + quoted.bodyJobs(wanted, loadable: loadable).filter { !author.contains($0) }
    }
    guard case .repost = body else { return [] }
    return note.profile == nil ? [.profile(note.author)] : []
  }

  /// The author's profile, else the check of its address (when the row draws one), avatar and name emoji.
  func profileJobs(_ wanted: (String, ImageUse) -> ResolveJob?, address drawsAddress: Bool) -> [ResolveJob] {
    guard let profile, profile.isStored else { return [.profile(author)] }
    var jobs: [ResolveJob] = []
    if drawsAddress, let address = profile.nip05, resolved.nip05 == nil {
      jobs.append(.nip05(author, address: address))
    }
    if let url = profile.picture, let job = wanted(url, .avatar) { jobs.append(job) }
    return jobs + HomeEmojiText.pictures(in: profile.name ?? "", emoji: profile.emoji).compactMap(wanted)
  }

  /// The profiles of the people the text names, its emoji and the media pictures (no video, four at most).
  private func bodyJobs(_ wanted: (String, ImageUse) -> ResolveJob?, loadable: (String) -> Bool) -> [ResolveJob] {
    switch body {
    case .repost, .activity:
      return []
    case .media(let media):
      let use = HomeMedia.use(count: media.count)
      let learning = learningMediaURL
      return textJobs(wanted)
        + media.prefix(HomeMediaLayout.shownTiles).filter { !$0.isVideo }.compactMap { item in
          // Also when the picture is ready but its box knows no size for it: its job announces the size again (a list
          // that started after another loaded the picture would otherwise keep the cap box).
          item.url == learning && resolved.mediaSize == nil && loadable(item.url)
            ? .image(item.url, use) : wanted(item.url, use)
        }
    case .text:
      return textJobs(wanted)
    }
  }

  /// The profiles of the people the text names, and its emoji.
  func textJobs(_ wanted: (String, ImageUse) -> ResolveJob?) -> [ResolveJob] {
    mentions.filter { mentionNames[$0] == nil && $0 != author }.map(ResolveJob.profile)
      + HomeEmojiText.pictures(in: text, emoji: emoji).compactMap(wanted)
  }

  /// Every picture URL the post may draw, for matching a picture that became ready: a few dozen at most, since the
  /// emoji are only those the name and the text draw. A repost's strip draws the reposter's; the post it draws is
  /// matched on its own (`updatingShown`).
  func pictureURLs() -> Set<String> {
    var urls = Set<String>()
    if let profile {
      if let picture = profile.picture { urls.insert(picture) }
      urls.formUnion(profile.emoji.values)
    }
    urls.formUnion(emoji.values)
    if let url = activityEmojiURL { urls.insert(url) }
    if case .media(let media) = body { urls.formUnion(media.map(\.url)) }
    if let image = resolved.linkPreview?.image { urls.insert(image) }
    return urls
  }
}

// MARK: Resolver results

extension HomeMaterializer {
  /// Applies what resolvers brought (decision 0002, "Resolvers"): an address's verdict to the author's posts while the
  /// address is still their profile's, a read page to the posts linking it, a ready picture to the posts that draw it,
  /// a picture's size and blurhash to the posts whose link page or event did not state them (`learned`), a lookup's end
  /// to the cards that wait for its notes (`notesEnded`).
  /// Each rule reaches a post and the post its repost draws, keyed by what each shows (a repost reports the change).
  /// Returns the posts whose content changed, in timeline order; a read page and a picture's size may change a row's
  /// layout (`HomeRowLayout`), which the timeline declares. Verdicts, pages and what is known of pictures are kept
  /// for posts accepted later.
  public mutating func apply(_ results: [ResolveResult]) -> [EventID] {
    let changed = applyToPosts(results)
    guard activityRows == nil else { return rows(of: Array(changed)) }
    return changed.filter { !isRemoved($0) }.sorted { order(of: $0) < order(of: $1) }
  }

  private mutating func applyToPosts(_ results: [ResolveResult]) -> Set<EventID> {
    var changed = Set<EventID>()
    for result in results {
      switch result {
      case .nip05(let author, let address, let verdict):
        nip05Verdicts[author] = (address, verdict)
        changed.formUnion(
          updateShown { post in
            guard post.author == author, post.profile?.nip05 == address else { return }
            post.resolved.nip05 = verdict
          })
      case .preview(let url, let preview):
        changed.formUnion(pageRead(url, preview))
      case .pictureSize(let url, let size):
        changed.formUnion(learned([url: PictureFacts(size: size)]))
      case .facts(let facts):
        changed.formUnion(learned(facts))
      case .image(let url, _):
        changed.formUnion(
          updateShown { post in
            if post.pictureURLs().contains(url) { post.resolved.picturesReady += 1 }
          })
      case .notes(let notFound, let failed):
        changed.formUnion(notesEnded(notFound: notFound, failed: failed))
      case .profilesAsked:
        continue
      }
    }
    return changed
  }

  /// Applies `change` to every accepted post and to the post each repost draws; the posts that changed.
  mutating func updateShown(_ change: (inout HomePost) -> Void) -> [EventID] {
    var changed: [EventID] = []
    for id in posts.keys where !isRemoved(id) {
      guard var post = posts[id], post.updatingShown(change) else { continue }
      posts[id] = post
      changed.append(id)
    }
    return changed
  }

  /// A link's page was read: the posts linking it that had not read it. The first answer counts for this list's life: a
  /// page read again, because it was read long ago, changes no card that shows.
  private mutating func pageRead(_ url: String, _ preview: LinkPreview?) -> [EventID] {
    guard !previews.keys.contains(url) else { return [] }
    previews[url] = .some(preview)
    let pictures = pictures
    return updateShown { post in
      guard post.link == url, !post.resolved.linkRead else { return }
      post.resolved.linkRead = true
      post.resolved.linkPreview = preview
      post.take(pictures)
    }
  }

  /// What the server of the address on the stored profile of `person` said, if it was asked.
  public func addressVerdict(of person: PublicKey) -> NIP05Verdict? { addressVerdict(of: person, on: profile(person)) }

  private func addressVerdict(of person: PublicKey, on profile: HomeProfile?) -> NIP05Verdict? {
    guard let address = profile?.nip05, let known = nip05Verdicts[person], known.address == address else { return nil }
    return known.verdict
  }

  /// What resolvers brought before the post was accepted, or before its author's profile changed. A repost's target
  /// gets them when it is filled (`HomeMaterializer.shownTarget`).
  func withKnownResults(_ post: HomePost) -> HomePost {
    var post = post
    post.resolved.nip05 = addressVerdict(of: post.author, on: post.profile)
    if let link = post.link, let read = previews[link] {
      post.resolved.linkRead = true
      post.resolved.linkPreview = read
    }
    post.take(pictures)
    return post
  }
}
