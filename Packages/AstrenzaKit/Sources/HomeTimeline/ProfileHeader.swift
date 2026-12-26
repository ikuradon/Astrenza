import NostrKit
import ResolverCore

/// What a profile's header shows (decision 0002, "Profiles"): the author's newest stored kind 0 (name, avatar, banner,
/// NIP-05 address, bio) and kind 3 (the follow count), and what the resolvers brought for them. Content only: every part
/// draws in a box the header reserved from its first frame, so nothing here changes its height but `expanded`, which
/// only the user's "more" and "less" set.
public struct ProfileHeader: Hashable, Sendable {
  public let author: PublicKey
  /// The newest stored kind 0 that is a profile; `nil` until one is stored (the header shows the short key).
  public private(set) var profile: HomeProfile?
  /// The bio as written, at most its first `bioCap` Unicode scalars (empty without one).
  public private(set) var about = ""
  /// A kind 0's bio is untrusted and has no bound but a relay's message size, and the header lays it out at every
  /// draw (to know whether "more" shows) and in full when open. Counted in Unicode scalars, not characters: one
  /// character can hold any number of combining marks.
  public static let bioCap = 4_000
  /// The kind 0's custom emoji that the bio draws, by shortcode (`HomeEmojiText.drawn`).
  public private(set) var aboutEmoji: [String: String] = [:]
  /// The follows of the newest stored kind 3; `nil` until one is stored.
  public private(set) var followCount: Int?
  /// Whether the server of the profile's current address names the author's key; `nil` while that is not known.
  public private(set) var nip05: NIP05Verdict?
  /// Counts the header's pictures that became ready in the image cache, so the header draws again.
  public private(set) var picturesReady = 0
  /// The relays are asked for the profile and the follow list: the places of what is not stored say that it may still
  /// come.
  public var isAwaited = false
  /// The user opened the whole bio ("more"): the one change of the header's height, declared by the list.
  public var expanded = false

  private var profileOrder: HomeOrder?
  private var contactsOrder: HomeOrder?
  /// The last verdict with its address, kept for a newer kind 0 that names the same address.
  private var verdict: Verdict?

  private struct Verdict: Hashable, Sendable {
    let address: NIP05Address
    let value: NIP05Verdict
  }

  public init(author: PublicKey) {
    self.author = author
  }

  /// Takes the author's kind 0 and kind 3 among `events` (any kinds and authors, in any order): a newer one replaces
  /// the one known (NIP-01: the later `created_at`, then the lower id). Returns whether anything shown changed.
  public mutating func ingest(_ events: [Event]) -> Bool {
    let before = self
    for event in events where event.pubkey == author {
      let order = HomeOrder(createdAt: event.createdAt, id: event.id)
      switch event.kind {
      case 0:
        guard profileOrder.map({ order < $0 }) ?? true, let metadata = ProfileMetadata(event: event) else { continue }
        profileOrder = order
        let emoji = event.customEmojiByShortcode.mapValues(\.imageURL)
        let profile = HomeProfile(metadata, of: event).following(self.profile)
        self.profile = profile
        about = String(String.UnicodeScalarView((metadata.about ?? "").unicodeScalars.prefix(Self.bioCap)))
        aboutEmoji = HomeEmojiText.drawn(in: about, emoji: emoji)
        nip05 = verdict.flatMap { $0.address == profile.nip05 ? $0.value : nil }
      case 3:
        guard contactsOrder.map({ order < $0 }) ?? true else { continue }
        contactsOrder = order
        followCount = RelayLists.follows(contactList: event).count
      default:
        continue
      }
    }
    return self != before
  }

  /// What resolvers brought: the verdict on the author's current address, and the header's pictures that became
  /// ready. Returns whether anything shown changed.
  public mutating func apply(_ results: [ResolveResult]) -> Bool {
    let before = self
    let urls = pictureURLs()
    for result in results {
      switch result {
      case .nip05(let author, let address, let value) where author == self.author:
        verdict = Verdict(address: address, value: value)
        if profile?.nip05 == address { nip05 = value }
      case .image(let url, _) where urls.contains(url):
        picturesReady += 1
      default:
        continue
      }
    }
    return nip05 != before.nip05 || picturesReady != before.picturesReady
  }

  /// The resolver jobs the header still needs, in the order it shows them: the profile, else the check of its address,
  /// the banner, the avatar, and the emoji of the name and the bio. `ready` says whether a picture is in the image
  /// cache's memory; `loadable` whether a URL may be asked for at all.
  public func resolveJobs(ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool) -> [ResolveJob] {
    guard let profile else { return [.profile(author)] }
    var jobs: [ResolveJob] = []
    if let address = profile.nip05, nip05 == nil { jobs.append(.nip05(author, address: address)) }
    return jobs + pictureJobs(ready: ready, loadable: loadable)
  }

  /// The pictures that a tap on the header's avatar asks for in mobile data mode (R7), where only the cache serves them
  /// before one: the banner, the avatar and the emoji of the name and the bio that may be asked for and are not ready.
  public func waitingForTap(ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool) -> [ResolveJob] {
    pictureJobs(ready: ready, loadable: loadable)
  }

  private func pictureJobs(ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool) -> [ResolveJob] {
    guard let profile else { return [] }
    func wanted(_ url: String, _ use: ImageUse) -> ResolveJob? {
      loadable(url) && !ready(url, use) ? .image(url, use) : nil
    }
    var jobs: [ResolveJob] = []
    if let banner = profile.banner, let job = wanted(banner, Self.bannerUse) { jobs.append(job) }
    if let picture = profile.picture, let job = wanted(picture, .avatar) { jobs.append(job) }
    var seen = Set<String>()
    let emoji =
      HomeEmojiText.used(in: profile.name ?? "", emoji: profile.emoji).map(\.url)
      + HomeEmojiText.used(in: about, emoji: aboutEmoji).map(\.url)
    for url in emoji where seen.insert(url).inserted {
      if let job = wanted(url, .emoji) { jobs.append(job) }
    }
    return jobs
  }

  /// The banner is decoded like a single media box's picture: the widest box of the app, and the same download cap.
  public static let bannerUse = ImageUse.media

  /// Every picture URL the header may draw, for matching a picture that became ready.
  func pictureURLs() -> Set<String> {
    guard let profile else { return [] }
    var urls = Set(profile.emoji.values).union(aboutEmoji.values)
    if let picture = profile.picture { urls.insert(picture) }
    if let banner = profile.banner { urls.insert(banner) }
    return urls
  }
}
