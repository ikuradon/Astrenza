import HomeTimeline
import NostrKit
import Observation
import ResolverCore

/// What people did with the opened post: the others from the store (`PostThreadFeed.readReactions`), the account from its own
/// marks, which show at the tap (`OwnActivityModel`).
@MainActor @Observable
public final class PostReactionsSource {
  /// Without the account's own. An emoji keeps the place it was first shown at, so none moves away under a finger; a pull to
  /// refresh puts those with the most people first again.
  private var emoji: [ReactionEmoji] = []
  private var people: [ReactionEmoji: [PublicKey]] = [:]
  private var sets: [ReactionEmoji: EventCoordinate] = [:]
  private var reposters: [PublicKey] = []
  /// The versions an opened article was shown in, the newest last. The store keeps only that one, so a tap reacts to
  /// it, while the others' reactions are to the version the page was opened with.
  private var versions: [EventID] = []
  private var quotes = 0
  private var quotesAreCut = false
  /// Who zapped it, and how much of it in satoshis, the most first.
  public private(set) var zaps: [(person: PublicKey, satoshis: Int64)] = []
  private var satoshis: Int64?
  /// Relays have more than was asked for.
  private var isCutByRelays = false
  private var isCutByStore = false
  /// The numbers are the least there are.
  public var isCut: Bool { isCutByRelays || isCutByStore }
  /// What relays say they have beyond that.
  public var counted = PostCounts()
  /// How asking relays went, for a list of people that has nobody to show: of the reactions and reposts, and of the zaps.
  public enum Asking: Sendable {
    case running
    case ended
    /// Some relay said nothing.
    case unanswered
  }
  public private(set) var acts = Asking.running
  public private(set) var zapsAsked = Asking.running
  /// Counts the chips' pictures that became ready, and what came in of the people: their profiles and their pictures.
  public private(set) var picturesReady = 0
  public private(set) var peopleReady = 0
  @ObservationIgnored private let own: OwnActivityModel?
  @ObservationIgnored private var read: PostReactionsRead?
  @ObservationIgnored private var sortsAgain = false
  /// Asked for once: the cache may give a picture up again.
  @ObservationIgnored private var delivered: Set<ResolveJob> = []
  /// The people the open list of them shows.
  @ObservationIgnored private var peopleOnScreen: Set<PublicKey> = []

  init(own: OwnActivityModel?) { self.own = own }

  /// The post the last read was of.
  public var post: EventID? { read?.post }
  /// The reactions, reposts and quotes it found, which somebody may have taken back.
  public var events: Set<EventID> { read?.ids ?? [] }

  private static let maximumParts = 200

  // MARK: What shows

  func shows(version: EventID) {
    if versions.last != version { versions = versions.filter { $0 != version } + [version] }
  }

  /// The posts among whose marks the account's own are, the one a tap reacts to last.
  private func posts(of post: EventID) -> [EventID] { [post] + versions.filter { $0 != post } }

  /// The emoji the account reacted with.
  private func mine(on post: EventID) -> [ReactionEmoji] {
    var seen: Set<ReactionEmoji> = []
    return posts(of: post).flatMap { own?.emoji(on: $0) ?? [] }.filter { seen.insert($0).inserted }
  }

  private func isReposted(_ post: EventID) -> Bool { posts(of: post).contains { own?.isReposted($0) == true } }

  func shown(on post: EventID) -> PostThreadReactions {
    var shown = PostThreadReactions(post: post)
    let (posts, mine) = (posts(of: post), mine(on: post))
    func chip(_ emoji: ReactionEmoji) -> PostThreadReactions.Chip? {
      let given = mine.contains(emoji) ? posts.filter { own?.emoji(on: $0).contains(emoji) == true } : []
      let count = (people[emoji]?.count ?? 0) + (given.isEmpty ? 0 : 1)
      return count == 0
        ? nil
        : .init(
          emoji: emoji, count: count, isOwn: !given.isEmpty, posts: given.isEmpty ? posts.suffix(1) : given,
          set: set(of: .reaction(emoji)))
    }
    let listed = Set(emoji)
    let chips = (emoji + mine.filter { !listed.contains($0) }).compactMap(chip)
    let most = PostThreadReactions.maximumChips
    shown.chips = chips.prefix(most) + chips.dropFirst(most).filter(\.isOwn)
    shown.others = chips.count - shown.chips.count
    shown.isReposted = isReposted(post)
    shown.isCut = isCut || acts == .unanswered
    let read = (reactions: chips.reduce(0) { $0 + $1.count }, reposts: reposters.count + (shown.isReposted ? 1 : 0))
    shown.reposts = max(read.reposts, isCut ? counted.reposts ?? 0 : 0)
    shown.counted = isCut ? counted.reactions.flatMap { $0 > read.reactions ? $0 : nil } : nil
    (shown.quotes, shown.quotesAreCut) = (quotes, quotesAreCut)
    (shown.satoshis, shown.picturesReady) = (satoshis, picturesReady)
    return shown
  }

  /// The set of emoji a custom one is from, as whoever reacted with it says.
  func set(of part: PostReactionsPart) -> EventCoordinate? {
    guard case .reaction(let emoji) = part, emoji.custom != nil else { return nil }
    return sets[emoji] ?? emoji.custom?.setAddress.flatMap { $0.kind == EmojiList.setKind ? $0 : nil }
  }

  /// Everybody who did it, the account first.
  public func people(of part: PostReactionsPart, on post: EventID) -> [PublicKey] {
    let me = own.map { [$0.account] } ?? []
    switch part {
    case .reaction(let emoji):
      return (mine(on: post).contains(emoji) ? me : []) + (people[emoji] ?? [])
    case .reposts: return (isReposted(post) ? me : []) + reposters
    case .zaps: return zaps.map(\.person)
    }
  }

  /// When somebody of `people(of:on:)` did it, as far as the last read says; not of zaps, of which one can give several.
  public func time(of person: PublicKey, in part: PostReactionsPart) -> Int64? {
    switch part {
    case .reaction(let emoji): read?.reactions.time(of: person, reacting: emoji)
    case .reposts: read?.reactions.time(of: person, reacting: nil)
    case .zaps: nil
    }
  }

  /// Everything anybody did, for the list of who did it: of a flood of emoji the first.
  public func parts(on post: EventID) -> [PostReactionsPart] {
    let mine = mine(on: post).filter { !emoji.contains($0) }
    let all = (mine + emoji).prefix(Self.maximumParts).map(PostReactionsPart.reaction) + [.reposts, .zaps]
    return all.filter { !people(of: $0, on: post).isEmpty }
  }

  // MARK: What was read

  public func take(_ read: PostReactionsRead) {
    guard read.number > self.read?.number ?? 0 else { return }
    self.read = read
    let me = own?.account
    let groups = read.reactions.groups
    let next = Dictionary(uniqueKeysWithValues: groups.map { ($0.emoji, $0.people.filter { $0 != me }) })
    if next != people { people = next }
    let from = groups.reduce(into: [:]) { $0[$1.emoji] = $1.set }
    if from != sets { sets = from }
    let known = sortsAgain ? [] : emoji
    sortsAgain = false
    let isKnown = Set(known)
    let order = known + groups.map(\.emoji).filter { !isKnown.contains($0) }
    if order != emoji { emoji = order }
    let shared = read.reactions.reposters.filter { $0 != me }
    if shared != reposters { reposters = shared }
    if read.isCut != isCutByStore { isCutByStore = read.isCut }
    if read.quotes != quotes { quotes = read.quotes }
    if read.quotesAreCut != quotesAreCut { quotesAreCut = read.quotesAreCut }
  }

  /// The profiles or the pictures of some people came.
  func peopleCame() { peopleReady += 1 }

  /// The next read puts the emoji with the most people first.
  public func sortAgain() { sortsAgain = true }

  /// How asking the relays for reactions and reposts ended.
  public func asked(isCut: Bool, isUnanswered: Bool = false) {
    if isCut != isCutByRelays { isCutByRelays = isCut }
    let acts = isUnanswered ? Asking.unanswered : .ended
    if acts != self.acts { self.acts = acts }
  }

  /// And for zaps.
  public func askedForZaps(isUnanswered: Bool) {
    let asked = isUnanswered ? Asking.unanswered : .ended
    if asked != zapsAsked { zapsAsked = asked }
  }

  /// `senders`: in millisatoshis.
  public func take(zaps senders: [PublicKey: Int64], satoshis: Int64) {
    let sorted = senders.map { (person: $0.key, satoshis: $0.value / 1_000) }
      .sorted { ($0.satoshis, $1.person) > ($1.satoshis, $0.person) }
    if !zaps.elementsEqual(sorted, by: ==) { zaps = sorted }
    if satoshis != self.satoshis { self.satoshis = satoshis }
  }

  /// A batch the store inserted brings a reaction to the post or a quote of it, or takes back one that was read.
  public func touches(_ batch: [Event]) -> Bool {
    guard let read else { return !batch.isEmpty }
    return batch.contains { event in
      if event.kind == 5 {
        return event.tags.contains { tag in
          tag.name == "e" && tag.value.flatMap(EventID.init(hex:)).map(read.ids.contains) == true
        }
      }
      return PostReactions.kinds.contains(event.kind) && PostReactions.target(of: event) == read.post
        || event.isQuote(of: read.post)
    }
  }

  // MARK: Pictures and people

  func appeared(_ person: PublicKey) { peopleOnScreen.insert(person) }
  func disappeared(_ person: PublicKey) { peopleOnScreen.remove(person) }

  /// A profile of theirs is waited for.
  func shows(_ person: PublicKey) -> Bool { peopleOnScreen.contains(person) || named.contains(person) }

  /// The people the chips' menus name.
  private var named: Set<PublicKey> {
    guard let read else { return [] }
    return Set(read.reactions.named + zaps.prefix(PostReactions.namedOfEach).map(\.person))
  }

  private func emojiJobs(on post: EventID) -> [ResolveJob] {
    shown(on: post).chips.compactMap { $0.emoji.custom.map { .image($0.imageURL, $0.use) } }
  }

  /// Among the zaps nobody is masked, so what is loaded of these people is their own.
  private func profile(of person: PublicKey, _ profile: (PublicKey) -> HomeProfile?) -> HomeProfile? {
    zaps.contains { $0.person == person } ? profile(person)?.unmasked : profile(person)
  }

  /// The pictures of the emoji, those of the people the open list shows, and the profiles of these and of the people a
  /// menu names.
  func jobs(on post: EventID, profile: (PublicKey) -> HomeProfile?, ready: (String, ImageUse) -> Bool) -> [ResolveJob] {
    let shown = peopleOnScreen.sorted().flatMap { person in
      self.profile(of: person, profile).flatMap { $0.isStored ? $0.pictureJobs : nil } ?? [.profile(person)]
    }
    let unknown = named.subtracting(peopleOnScreen).sorted().filter { person in
      guard let profile = self.profile(of: person, profile) else { return true }
      return !profile.isStored && profile.name == nil
    }
    return (emojiJobs(on: post) + shown + unknown.map(ResolveJob.profile)).filter { job in
      guard case .image(let url, let use) = job else { return true }
      return !delivered.contains(job) && HomeTimelineSource.isLoadable(url) && !ready(url, use)
    }
  }

  func receive(_ results: [ResolveResult], on post: EventID, profile: (PublicKey) -> HomeProfile?) {
    let emoji = Set(emojiJobs(on: post))
    let people = Set(peopleOnScreen.flatMap { self.profile(of: $0, profile)?.pictureJobs ?? [] })
    for case .image(let url, let use) in results {
      let job = ResolveJob.image(url, use)
      guard emoji.contains(job) || people.contains(job), delivered.insert(job).inserted else { continue }
      if emoji.contains(job) { picturesReady += 1 }
      if people.contains(job) { peopleReady += 1 }
    }
  }
}

extension HomeProfile {
  /// What a row that shows only the person draws of them.
  var pictureJobs: [ResolveJob] {
    (picture.map { [.image($0, .avatar)] } ?? [])
      + HomeEmojiText.pictures(in: name ?? "", emoji: emoji).map { .image($0.url, $0.use) }
  }
}
