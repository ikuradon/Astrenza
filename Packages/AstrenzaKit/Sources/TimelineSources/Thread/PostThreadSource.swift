import HomeTimeline
import NostrKit
import Observation
import ResolverCore
import SyncCore

/// What a post's detail draws: the order of the conversation (`PostThread`) and each note as a post, with its profile,
/// its cards and what the resolvers brought (`HomeMaterializer`, the rules Home's rows have). It holds the notes last
/// read from the store (`PostThreadFeed`) and tells its own resolvers which rows are on screen.
@MainActor @Observable
public final class PostThreadSource {
  /// `nil` until the store was read.
  public private(set) var thread: PostThread?
  private var materializer = HomeMaterializer(authors: nil, rowCap: .max)
  /// The rules the next read is judged by (`PostThreadFeed.read`).
  @ObservationIgnored public private(set) var mutes: MuteRules
  @ObservationIgnored private var read: PostThreadRead?
  @ObservationIgnored private var lookups: [EventID: PostThread.Missing] = [:]
  /// The people drawn, the authors and those a text names: a newer profile of one changes a row.
  @ObservationIgnored private var people: Set<PublicKey> = []
  @ObservationIgnored private let links: HomeLinkMemory?
  @ObservationIgnored private let pictureReady: (String, ImageUse) -> Bool
  /// Where the rows' needs go; `nil`: rows show stored profiles only.
  @ObservationIgnored public var resolverFeed: (any HomeResolverFeed)? { didSet { windowChanged() } }
  @ObservationIgnored private var requests = HomeResolveWindow()
  @ObservationIgnored private var onScreen: Set<EventID> = []
  @ObservationIgnored private var windowWaits = false

  /// `links`: the link pages and picture sizes the account's other lists learned (`HomeLinkMemory`).
  public init(
    links: HomeLinkMemory? = nil, mutes: MuteRules = .none,
    pictureReady: @escaping (String, ImageUse) -> Bool = { _, _ in false }
  ) {
    self.links = links
    self.mutes = mutes
    self.pictureReady = pictureReady
    // A conversation keeps the place of a muted note: what answers it stands below it.
    materializer.collapsesMuted = true
    if let links { _ = materializer.apply(links.known) }
  }

  /// The post as its row draws it; `nil` when its place shows none.
  public func post(_ id: EventID) -> HomePost? { materializer.post(id) }

  /// The author of the opened post, once it is stored: who the replies are written to.
  public var openedAuthor: PublicKey? { (read?.opened).flatMap { read?.notes[$0]?.pubkey } }

  /// The start of the conversation the opened post says it is in; `nil` for a post that answers none.
  public var conversationStart: EventID? {
    (read?.opened).flatMap { read?.notes[$0] }.flatMap(PostThread.references)?.root?.id
  }

  /// The notes whose replies belong below the opened post: that post, stored or not, then its stored replies.
  public var answerable: [EventID] {
    guard let thread else { return [] }
    return [thread.opened.id] + thread.replies.map(\.id).filter { read?.notes[$0] != nil }
  }

  // MARK: The store

  public func take(_ read: PostThreadRead) {
    guard read.number > self.read?.number ?? 0 else { return }
    self.read = read
    materializer.alwaysShown = read.opened
    let events = Array(read.notes.values)
    let drawn = materializer
    _ = materializer.judged(read.muted.ids, among: Set((events + read.context).map(\.id))) { drawn.post($0) }
    _ = materializer.ingest(events, context: read.context, muted: read.muted.ids)
    let posts = read.notes.keys.compactMap(materializer.post)
    let named = posts.flatMap { $0.mentions + ($0.quotedPost?.mentions ?? []) }
    people = Set(read.notes.values.map(\.pubkey) + read.context.map(\.pubkey) + named)
    arrange()
    windowChanged()
  }

  /// A batch the store inserted changes this conversation: a reply or a deletion naming a note of it, a note it waits
  /// for, or a profile of an author in it. Anything does before the first read, which the batch may be newer than.
  public func touches(_ batch: [Event]) -> Bool {
    guard let read, let thread else { return !batch.isEmpty }
    return batch.contains { event in
      if thread.wanted[event.id] != nil || materializer.waitsForCard(event.id) { return true }
      switch event.kind {
      case 0, 5: return people.contains(event.pubkey)
      case 1:
        return event.tags.contains { tag in
          guard tag.name == "e", let id = tag.value.flatMap(EventID.init(hex:)) else { return false }
          return read.notes[id] != nil || thread.wanted[id] != nil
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

  /// The mutes changed: the caller reads the conversation again, and that read dims what shows.
  public func setMutes(_ rules: MuteRules) { mutes = rules }

  /// A pull to refresh, once the conversation was read by the rules now: dimmed notes collapse, and those no longer
  /// muted show.
  public func settleMutes() {
    if !materializer.settleMutes().changed.isEmpty { windowChanged() }
  }

  private func arrange() {
    guard let read else { return }
    let next = PostThread(
      opened: read.opened, notes: read.notes, deleted: Set(read.notes.keys.filter(materializer.isRemoved)),
      lookups: lookups)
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
    for id in result.failed where lookups[id] != .deleted { lookups[id] = .failed }
    for id in result.notFound where lookups[id] != .deleted { lookups[id] = .notFound }
    arrange()
  }

  // MARK: Rows

  /// A row's tap that changes the screen itself; a load goes to its resolvers.
  public func perform(_ action: TimelineRowAction) {
    switch action {
    case .load(let job): resolverFeed?.send(.tapped(job))
    case .revealPost(let id): revealed(materializer.revealPost(of: id))
    case .revealQuote(let id): revealed(materializer.revealQuote(of: id))
    case .expandBio, .showTab: break
    }
  }

  /// What a content warning covered shows now: its pictures may be needed.
  private func revealed(_ rows: [EventID]) {
    if !rows.isEmpty { windowChanged() }
  }

  public func appeared(_ id: EventID) {
    onScreen.insert(id)
    windowChanged()
  }

  public func disappeared(_ id: EventID) {
    onScreen.remove(id)
    windowChanged()
  }

  // MARK: Resolvers

  /// The resolvers take no job while the list moves, so a fling loads nothing it only passes.
  public func moving(_ moves: Bool) {
    resolverFeed?.send(.moving(moves))
  }

  /// Mobile data mode changed: the rows' jobs go out again, since the ones it held back were dropped.
  public func setMobileData(_ on: Bool) {
    resolverFeed?.send(.mobileData(on))
    windowChanged()
  }

  /// What the resolvers brought: a badge, a picture, a link's page, or how a card's lookup ended.
  public func receive(resolved results: [ResolveResult]) {
    requests.received(results)
    links?.record(results)
    if !materializer.apply(results).isEmpty { windowChanged() }
  }

  /// The rows on screen changed, or what they need: their jobs go out once in this turn of the main actor, however many
  /// rows a scroll or a read changed.
  private func windowChanged() {
    guard resolverFeed != nil, !windowWaits else { return }
    windowWaits = true
    Task {
      windowWaits = false
      sendWindow()
    }
  }

  private func sendWindow() {
    guard let resolverFeed, let thread else { return }
    let posts = (thread.parents + [thread.opened] + thread.replies).map(\.id).filter(onScreen.contains).compactMap(post)
    let jobs = requests.jobs(
      visible: posts, ahead: [], ready: pictureReady, loadable: HomeTimelineSource.isLoadable)
    resolverFeed.send(
      .window(visible: jobs.visible, ahead: []), noteHints: HomeTimelineSource.noteHints(of: posts))
  }
}
