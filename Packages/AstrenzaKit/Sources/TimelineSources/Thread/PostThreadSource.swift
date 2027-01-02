import HomeTimeline
import NostrKit
import Observation
import ResolverCore
import SyncCore

/// What a post's detail draws: the order of the conversation (`PostThread`) and each note as a post (`PostRowsSource`).
/// It holds the notes last read from the store (`PostThreadFeed`).
@MainActor @Observable
public final class PostThreadSource: PostRowsSource {
  /// `nil` until the store was read.
  public private(set) var thread: PostThread?
  @ObservationIgnored private var read: PostThreadRead?
  @ObservationIgnored private var lookups: [EventID: PostThread.Missing] = [:]
  /// What people did with the opened post.
  public let reactions: PostReactionsSource
  /// The people drawn, the authors and those a text or a reply line names: a newer profile of one changes a row.
  @ObservationIgnored private var people: Set<PublicKey> = []

  /// `own`: what the account did, which shows among the reactions.
  public init(
    links: HomeLinkMemory? = nil, mutes: MuteRules = .none, own: OwnActivityModel? = nil,
    pictureReady: @escaping (String, ImageUse) -> Bool = { _, _ in false }
  ) {
    reactions = PostReactionsSource(own: own)
    super.init(links: links, mutes: mutes, pictureReady: pictureReady)
  }

  override func prepare(_ materializer: inout HomeMaterializer) {
    // A conversation keeps the place of a muted note: what answers it stands below it.
    materializer.collapsesMuted = true
    materializer.takesEveryPost = true
  }

  override var drawn: [EventID] {
    thread.map { ($0.parents + [$0.opened]).map(\.id) + materializer.openedCards + $0.replies.map(\.id) } ?? []
  }

  /// The opened post, as relays are asked for it.
  public var openedName: PostName? { read?.opened }

  /// Whether `name` is the opened post's; of an opened article also the id of the version that shows.
  public func isOpened(_ name: PostName) -> Bool {
    name == read?.opened || name.id.map { $0 == thread?.opened.id || $0 == read?.article?.id } ?? false
  }

  /// What relays are asked for a post of the conversation by.
  public func name(of id: EventID) -> PostName {
    if id == PostThreadFeed.unread, let opened = read?.opened { opened } else { .id(id) }
  }

  /// Of an article the newest version.
  override public func post(_ id: EventID) -> HomePost? { super.post(read?.articles[id]?.id ?? id) }

  /// The author of a listed note that is stored.
  public func author(of id: EventID) -> PublicKey? { read?.notes[id]?.pubkey }

  /// The author of the opened post, once it is stored: who the replies are written to.
  public var openedAuthor: PublicKey? { (thread?.opened.id).flatMap(author) }

  /// The relays the opened post says the posts it answers are on.
  public var namedRelays: [String] {
    guard let id = thread?.opened.id, let references = read?.notes[id]?.replyReferences else { return [] }
    return [references.root?.relay, references.parent.relay].compactMap(\.self)
  }

  /// What the relays are asked by.
  public var stored: ConversationWalk.Stored? {
    guard let read, let thread else { return nil }
    func post(_ id: EventID) -> ConversationWalk.Post {
      ConversationWalk.Post(id: id, author: read.notes[id]?.pubkey, createdAt: read.notes[id]?.createdAt ?? 0)
    }
    var stored = ConversationWalk.Stored(
      opened: post(thread.opened.id), start: thread.start.map(post),
      replies: thread.replies.map { post($0.id) }, isCut: thread.isCut, missing: thread.wantedInOrder)
    stored.isUnread = thread.opened.id == PostThreadFeed.unread
    return stored
  }

  // MARK: The people who reacted

  /// The stored profile of somebody the list of them or a menu shows; `reactions.peopleReady` counts what comes.
  /// Who zapped the post is never masked: it is about money.
  public func profile(of person: PublicKey, in part: PostReactionsPart? = nil) -> HomeProfile? {
    let profile = materializer.profile(person)
    return part == .zaps ? profile?.unmasked : profile
  }

  /// Whether that profile's address names them, as far as it was asked before.
  public func addressVerdict(of person: PublicKey) -> NIP05Verdict? { materializer.addressVerdict(of: person) }

  public func appeared(person: PublicKey) {
    reactions.appeared(person)
    windowChanged()
  }

  public func disappeared(person: PublicKey) {
    reactions.disappeared(person)
    windowChanged()
  }

  /// Also in the list of them and the menus.
  override public func setPetnames(_ petnames: Petnames) {
    super.setPetnames(petnames)
    reactions.peopleCame()
  }

  /// Profiles read for them.
  public func take(profiles: [Event]) {
    guard !profiles.isEmpty else { return }
    _ = materializer.ingest([], context: profiles)
    reactions.peopleCame()
    windowChanged()
  }

  /// Those of a batch the store inserted that are waited for.
  public func takeProfiles(in batch: [Event]) {
    take(profiles: batch.filter { $0.kind == 0 && reactions.shows($0.pubkey) })
  }

  override var otherJobs: [ResolveJob] {
    guard let thread else { return [] }
    return reactions.jobs(on: thread.opened.id, profile: materializer.profile, ready: pictureReady)
  }

  override public func receive(resolved results: [ResolveResult]) {
    if let thread { reactions.receive(results, on: thread.opened.id, profile: materializer.profile) }
    super.receive(resolved: results)
  }

  /// What the reactions need may have changed.
  public func take(_ read: PostReactionsRead) {
    reactions.take(read)
    take(profiles: read.profiles)
    windowChanged()
  }

  // MARK: The store

  public func take(_ read: PostThreadRead) {
    guard read.number > self.read?.number ?? 0 else { return }
    self.read = read
    materializer.alwaysShown = read.article?.id ?? read.thread.opened.id
    if let article = read.article { reactions.shows(version: article.id) }
    let events = Array(read.notes.values) + read.articles.values.filter { read.notes[$0.id] == nil }
    let drawn = materializer
    _ = materializer.judged(read.muted.ids, among: Set((events + read.context).map(\.id))) { drawn.post($0) }
    _ = materializer.ingest(events, context: read.context, muted: read.muted.ids)
    let posts = (events.map(\.id) + materializer.openedCards).compactMap(materializer.post)
    let named = posts.flatMap { post in
      [post, post.quotedPost, post.answered?.card.post].compactMap(\.self).flatMap(\.mentions)
        + [post.answered?.author].compactMap(\.self)
    }
    people = Set(read.notes.values.map(\.pubkey) + read.context.map(\.pubkey) + named)
    arrange()
    windowChanged()
  }

  /// A batch the store inserted changes this conversation: a reply or a deletion naming a note of it, a note it waits
  /// for, a version of the opened article, or a profile of an author in it. Anything does before the first read, which the batch may be newer than.
  public func touches(_ batch: [Event]) -> Bool {
    guard let read else { return !batch.isEmpty }
    return batch.contains { event in
      if read.thread.wanted[event.id] != nil || materializer.waitsForCard(event) { return true }
      if let address = event.articleAddress, .address(address) == read.opened { return true }
      switch event.kind {
      case 0: return people.contains(event.pubkey)
      case 5: return people.contains(event.pubkey) || read.authors.contains(event.pubkey)
      case 1:
        return event.tags.contains { tag in
          guard tag.name == "e", let id = tag.value.flatMap(EventID.init(hex:)) else { return false }
          return read.known.contains(id) || read.thread.wanted[id] != nil
        }
      default: return false
      }
    }
  }

  /// Remembers which notes of this conversation the batch deletes: one taken back before any relay had it leaves the
  /// store with its deletion, which then no read finds.
  public func noteDeletions(in batch: [Event]) {
    for event in batch where event.kind == 5 {
      for case let id? in event.tags.lazy.filter({ $0.name == "e" }).map({ $0.value.flatMap(EventID.init(hex:)) })
      where read?.notes[id]?.pubkey == event.pubkey {
        lookups[id] = .deleted
      }
    }
  }

  private func arrange() {
    guard let read else { return }
    let next = read.thread.with(lookups: lookups)
    if next != thread { thread = next }
  }

  // MARK: Lookups

  /// These notes are asked for (again): their places show that.
  public func lookupBegan(_ ids: [EventID]) {
    for id in ids where lookups[id] != .deleted { lookups[id] = nil }
    arrange()
  }

  /// How a lookup ended; a note it found shows from the store.
  public func lookupEnded(_ result: NoteLookupResult) {
    // Only the opened post is looked up by an address.
    for (names, end) in [(result.failed, PostThread.Missing.failed), (result.notFound, .notFound)] {
      for id in names.map({ $0.id ?? PostThreadFeed.unread }) where lookups[id] != .deleted { lookups[id] = end }
    }
    arrange()
  }
}
