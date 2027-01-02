import NostrKit
import ResolverCore
import ZapCore

/// What a profile's header shows (decision 0002, "Profiles"): the author's newest stored kind 0 (name, avatar, banner,
/// NIP-05 address, bio, website, lightning address) and kind 3 (the follow count, and whether it names the reader), the
/// names of the people the bio names, and what the resolvers brought for them. Content only: every part
/// draws in the room the header's row has for it (`TimelineSources`' `ProfileRoom`), so nothing here changes its height but
/// `expanded`, which only the user's "more" and "less" set, and the name they give the person.
public struct ProfileHeader: Hashable, Sendable {
  public let author: PublicKey
  /// The newest stored kind 0 that is a profile, with the name the user gave them; `nil` until one is stored (the header
  /// shows the short key), and without that name.
  public var profile: HomeProfile? { petnames.profile(stored, of: author) }
  private var stored: HomeProfile?
  private var petnames = Petnames.none
  public private(set) var bio = ProfileBio()
  /// The bio's text (empty without one).
  public var about: String { bio.text }
  /// A `HomeTextRun.link`.
  public private(set) var website: HomeTextRun?
  /// `name@example.com`, where they take zaps. Not a page alone (`lud06`), which names nobody.
  public private(set) var lightning: String?
  /// The follows of the newest stored kind 3; `nil` until one is stored.
  public private(set) var followCount: Int?
  /// The newest stored kind 3 names the reader; not said on the reader's own profile.
  public private(set) var followsReader = false
  /// Whether the server of the profile's current address names the author's key; `nil` while that is not known.
  public private(set) var nip05: NIP05Verdict?
  /// Counts the header's pictures that became ready in the image cache, so the header draws again.
  public private(set) var picturesReady = 0
  /// The relays are asked for the profile and the follow list: the places of what is not stored say that it may still
  /// come.
  public var isAwaited = false
  /// The user opened the whole bio ("more"): the one change of the header's height, declared by the list.
  public var expanded = false

  /// Whoever looks at it, unless it is their own.
  private let reader: PublicKey?
  /// The reader's own, which has entries nobody else's has.
  public let isOwn: Bool
  private var profileOrder: HomeOrder?
  private var contactsOrder: HomeOrder?
  /// The newest stored name of each of the people the bio names.
  private var named: [PublicKey: Named] = [:]
  /// The last verdict with its address, kept for a newer kind 0 that names the same address.
  private var verdict: Verdict?

  private struct Verdict: Hashable, Sendable {
    let address: NIP05Address
    let value: NIP05Verdict
  }

  private struct Named: Hashable, Sendable {
    let order: HomeOrder
    let name: String
  }

  public init(author: PublicKey, reader: PublicKey? = nil) {
    self.author = author
    isOwn = reader == author
    self.reader = isOwn ? nil : reader
  }

  /// Takes the author's kind 0 and kind 3 among `events` (any kinds and authors, in any order), and the kind 0 of the
  /// people the bio then names: a newer one replaces the one known (NIP-01: the later `created_at`, then the lower id).
  /// Returns whether anything shown changed.
  public mutating func ingest(_ events: [Event]) -> Bool {
    let before = self
    for event in events where event.pubkey == author {
      let order = HomeOrder(createdAt: event.createdAt, id: event.id)
      switch event.kind {
      case 0:
        guard profileOrder.map({ order < $0 }) ?? true, let metadata = ProfileMetadata(event: event) else { continue }
        profileOrder = order
        let profile = HomeProfile(metadata, of: event).following(stored)
        stored = profile
        bio = ProfileBio(metadata.about ?? "", emoji: event.customEmojiByShortcode.mapValues(\.imageURL))
        website = HomeTextRun.website(metadata.website)
        lightning = profile.takesZaps ? LightningAddress(profile: event.content)?.named : nil
        nip05 = verdict.flatMap { $0.address == profile.nip05 ? $0.value : nil }
      case 3:
        guard contactsOrder.map({ order < $0 }) ?? true else { continue }
        contactsOrder = order
        let follows = RelayLists.follows(contactList: event)
        followCount = follows.count
        followsReader = reader.map(follows.contains) ?? false
      default:
        continue
      }
    }
    nameMentions(events)
    return self != before
  }

  /// The names the user gave people from now on. Returns whether anything shown changed.
  public mutating func name(_ petnames: Petnames) -> Bool {
    let (profile, names) = (self.profile, bio.names)
    self.petnames = petnames
    nameMentions([])
    return self.profile != profile || bio.names != names
  }

  /// The user gave the person a name: the header has a line more then, with what they call themselves.
  public var hasPetname: Bool { petnames[author] != nil && profile?.isMasked != true }

  private mutating func nameMentions(_ events: [Event]) {
    guard !bio.mentions.isEmpty else { return }
    for event in events where event.kind == 0 && bio.mentions.contains(event.pubkey) {
      let order = HomeOrder(createdAt: event.createdAt, id: event.id)
      guard named[event.pubkey].map({ order < $0.order }) ?? true, let metadata = ProfileMetadata(event: event) else {
        continue
      }
      named[event.pubkey] = Named(order: order, name: HomeProfile(metadata).mentionName)
    }
    for person in bio.mentions {
      bio.names[person] = petnames.shownName(of: person).map(HomeProfile.mentionName) ?? named[person]?.name
    }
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
  /// the profiles of the people the bio names, the banner, the avatar, and the emoji of the name and the bio. `ready`
  /// says whether a picture is in the image cache's memory; `loadable` whether a URL may be asked for at all.
  public func resolveJobs(ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool) -> [ResolveJob] {
    guard let profile, profile.isStored else { return [.profile(author)] }
    var jobs: [ResolveJob] = []
    if let address = profile.nip05, nip05 == nil { jobs.append(.nip05(author, address: address)) }
    jobs += bio.mentions.filter { bio.names[$0] == nil }.map(ResolveJob.profile)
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
    let emoji =
      HomeEmojiText.pictures(in: profile.name ?? "", emoji: profile.emoji)
      + HomeEmojiText.pictures(in: bio.text, emoji: bio.emoji)
    for case let job? in emoji.map(wanted) where !jobs.contains(job) { jobs.append(job) }
    return jobs
  }

  /// The banner is decoded like a single media box's picture: the widest box of the app, and the same download cap.
  public static let bannerUse = ImageUse.media

  /// Every picture URL the header may draw, for matching a picture that became ready.
  func pictureURLs() -> Set<String> {
    guard let profile else { return [] }
    var urls = Set(profile.emoji.values).union(bio.emoji.values)
    if let picture = profile.picture { urls.insert(picture) }
    if let banner = profile.banner { urls.insert(banner) }
    return urls
  }
}
