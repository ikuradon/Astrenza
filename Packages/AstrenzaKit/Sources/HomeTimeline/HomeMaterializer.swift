import NostrKit
import ResolverCore

/// A row of the materialized home timeline.
public enum HomeRow: Hashable, Sendable {
  case post(EventID)
  /// The end of the materialized window: older posts stay in the store, loaded on demand later (UX-3). A fixed-height
  /// row with no action yet.
  case gap
}

/// What one ingest changed. The timeline source applies each part under the timeline's rules (decision 0002):
/// top inserts are held during a momentum and counted in "N new", late inserts and removals wait under R11, an append
/// below the last row applies at once, and a resolve changes no height.
public struct HomeUpdate: Hashable, Sendable {
  /// Posts newer than every accepted post, newest first.
  public var top: [EventID] = []
  /// Posts landing between accepted posts, newest first.
  public var late: [EventID] = []
  /// Posts older than every accepted post, appended below the last row, newest first.
  public var appended: [EventID] = []
  /// The window reached its row cap in this update: a gap row goes below the last row, and older posts are left out.
  public var appendsGap = false
  /// Accepted posts a deletion (kind 5) removed: shown ones, and ones still waiting to be shown.
  public var removed: [EventID] = []
  /// Accepted posts whose content changed without a change of height (an author's profile, a repost's stored target).
  public var resolved: [EventID] = []

  public init() {}

  public var isEmpty: Bool {
    top.isEmpty && late.isEmpty && appended.isEmpty && !appendsGap && removed.isEmpty && resolved.isEmpty
  }
}

/// Turns stored events into the home timeline's rows (decision 0002, M2b-6b): notes and reposts (kinds 1 and 6) of the
/// home authors, newest first in a stable order (`HomeOrder`). Pure: the caller feeds what the sync stored, and apart
/// from it the context it read from the store for those posts.
///
/// - A post newer than every accepted post is a top insert; one between accepted posts is a late insert; one older
///   than every accepted post is appended while the window is open (it closes with a gap row at `rowCap` rows, or at
///   once when the first page was cut by its limit). "Accepted" covers posts shown and posts still waiting to be shown,
///   so the order holds whatever applies first. The bounds a post is classified against are the newest and oldest
///   posts accepted: a deletion does not move them while the removed post's row may still be on screen (its removal
///   waits under R11), since a post landing next to it must wait too instead of moving shown rows. Once the source
///   reports the removal applied (`removalApplied(_:)`), the newest bound goes back to the newest post that can still
///   be shown. The oldest bound stays: the window covers the store down to it, and a closed window must still take a
///   post between the removed oldest post and the next one.
/// - A deletion (kind 5) removes a post only when its author wrote the post (NIP-09); only stored deletions are fed
///   here, and a deletion stored before its post keeps that post out.
/// - A profile (kind 0) newer than the one known resolves every post of its author and every card of a note by them.
///   A card's note (a quote's, a repost's target), once stored, resolves the post; until then the card shows the
///   lookup's end (`notesEnded(notFound:failed:)`). A card shows a deletion only by the stored note's author.
public struct HomeMaterializer: Sendable {
  public let authors: Set<PublicKey>
  /// Rows of the window before it closes with a gap row.
  public let rowCap: Int
  /// Notes that reply to another note (NIP-10) are posts; false: they are left out (a profile's "Posts" tab, decision
  /// 0002 "Profiles"). Reposts are never replies.
  public let includesReplies: Bool
  /// Accepted posts, in timeline order.
  public private(set) var order: [HomeOrder] = []
  /// The window is closed: older posts are left out, below the gap row.
  public private(set) var closed = false
  /// The classification bounds: the newest accepted post that is or can still be shown (removed ones included until
  /// their removal applied), and the oldest post ever accepted.
  private var newestAccepted: HomeOrder?
  private var oldestAccepted: HomeOrder?
  /// Removed posts whose rows may still be shown (their removal has not applied yet), by id.
  private var lingering: [EventID: HomeOrder] = [:]
  #if DEBUG
    /// A deliberate break for the real-data workload: the bounds follow deletions (the removed post's row may still
    /// be shown).
    public var boundsFollowDeletions = false
  #endif
  var posts: [EventID: HomePost] = [:]
  /// Resolver results kept for posts accepted later (`HomeResolved.swift`): the last badge verdict per author with its
  /// address, and every link page read.
  var nip05Verdicts: [PublicKey: (address: NIP05Address, verdict: NIP05Verdict)] = [:]
  var previews: [String: LinkPreview?] = [:]
  /// Authors of stored deletion requests, by the id they name.
  private var deletions: [EventID: Set<PublicKey>] = [:]
  private var removed: Set<EventID> = []
  private var profiles: [PublicKey: (order: HomeOrder, profile: HomeProfile)] = [:]
  /// Accepted posts by the note their card waits for (a quote, a repost's target).
  private var waitingCards: [EventID: Set<EventID>] = [:]
  /// Stored notes that cards show, by id.
  private var targets: [EventID: HomeRepostedNote] = [:]
  /// How the last lookup of a note no card shows ended, for posts accepted later (memory only, like the verdicts).
  private var cardEnds: [EventID: HomeCardNote.State] = [:]

  public static let defaultRowCap = 500

  public init(authors: Set<PublicKey>, rowCap: Int = Self.defaultRowCap, includesReplies: Bool = true) {
    self.authors = authors
    self.rowCap = rowCap
    self.includesReplies = includesReplies
  }

  /// The post as shown now (its latest profile and repost card); `nil` when it was never accepted or was removed.
  public func post(_ id: EventID) -> HomePost? {
    removed.contains(id) ? nil : posts[id]
  }

  /// Whether an accepted repost waits for this note as its target (the note was not stored when the repost came).
  public func waitsForTarget(_ id: EventID) -> Bool {
    waitingCards[id]?.contains { posts[$0]?.repostTarget == id } ?? false
  }

  /// Whether an accepted post's card (a quote's or a repost's) waits for this note.
  public func waitsForCard(_ id: EventID) -> Bool { waitingCards[id] != nil }

  public func isRemoved(_ id: EventID) -> Bool { removed.contains(id) }

  /// The source applied the removal of post `id` (its row left the list), or found it never had a row: the newest
  /// bound no longer holds it. With no post left to hold it, it falls back to the oldest bound, so a newer post is
  /// still a top insert.
  public mutating func removalApplied(_ id: EventID) {
    guard let key = lingering.removeValue(forKey: id), key == newestAccepted else { return }
    newestAccepted = ([order.first].compactMap { $0 } + lingering.values).min() ?? oldestAccepted
  }

  /// The profile known for `author`.
  public func profile(_ author: PublicKey) -> HomeProfile? { profiles[author]?.profile }

  /// The first page: `page` holds the stored page (newest first, as the store lists it) and `context` what showing it
  /// needs from the store (`ingest(_:context:)`). `cut`: the page reached its limit, so older posts exist in the store
  /// and the window closes below it. Returns the rows in order.
  public mutating func start(_ page: [Event], context: [Event] = [], cut: Bool) -> [HomeRow] {
    let update = ingest(page, context: context)
    if cut { closed = true }
    let rows = (update.top + update.late + update.appended).sorted { order(of: $0) < order(of: $1) }
    return rows.map(HomeRow.post) + (closed ? [.gap] : [])
  }

  /// `events`: what the store inserted (any kinds, in any order; others are ignored); its notes and reposts of the home
  /// authors are posts. `context`: what the store already held for showing them, read alongside (stored deletions,
  /// profiles and the notes cards show). Context is applied as deletions, profiles and cards only, never as a post: a
  /// card's note by a home author can be far older than the window, and shown as a row of its own it would sit out of
  /// place and move the window's older bound, so later older pages would wait as late inserts. Deletions apply first,
  /// then profiles, then the notes of cards, then posts (whose cards take a note of the same ingest).
  public mutating func ingest(_ events: [Event], context: [Event] = []) -> HomeUpdate {
    var update = HomeUpdate()
    var resolved = Set<EventID>()
    let all = context.isEmpty ? events : context + events
    for event in all where event.kind == 5 { applyDeletion(event, &update, &resolved) }
    for event in all where event.kind == 0 { applyProfile(event, &resolved) }
    for event in all where waitingCards[event.id] != nil { applyNote(event, &resolved) }
    let bounds = classificationBounds()
    let sorted = events.sorted {
      HomeOrder(createdAt: $0.createdAt, id: $0.id) < HomeOrder(createdAt: $1.createdAt, id: $1.id)
    }
    let candidates = sorted.filter { ($0.kind == 1 || $0.kind == 6) && authors.contains($0.pubkey) }
    let batch = candidates.isEmpty ? [:] : Dictionary(all.map { ($0.id, $0) }) { first, _ in first }
    for event in candidates {
      accept(event, bounds: bounds, batch: batch, &update)
    }
    let inserted = Set(update.top + update.late + update.appended)
    update.resolved = resolved.filter { !inserted.contains($0) && !removed.contains($0) && posts[$0] != nil }
      .sorted { order(of: $0) < order(of: $1) }
    return update
  }

  private func classificationBounds() -> Bounds {
    #if DEBUG
      if boundsFollowDeletions { return Bounds(newest: order.first, oldest: order.last) }
    #endif
    return Bounds(newest: newestAccepted, oldest: oldestAccepted)
  }

  private func order(of id: EventID) -> HomeOrder {
    posts[id].map(\.order) ?? HomeOrder(createdAt: .min, id: id)
  }

  // MARK: Posts

  /// The newest and oldest accepted posts before an ingest, removed ones included: a post is classified against them,
  /// not against posts of the same ingest, so a batch newer than every shown post is one top insert whatever its
  /// order.
  private struct Bounds {
    let newest: HomeOrder?
    let oldest: HomeOrder?
  }

  private mutating func accept(
    _ event: Event, bounds: Bounds, batch: [EventID: Event], _ update: inout HomeUpdate
  ) {
    guard posts[event.id] == nil, !removed.contains(event.id), includesReplies || !Self.isReply(event),
      var post = HomePost(event: event)
    else { return }
    if deletions[event.id]?.contains(event.pubkey) == true {
      removed.insert(event.id)
      return
    }
    let key = post.order
    let kind: WritableKeyPath<HomeUpdate, [EventID]>
    if let newest = bounds.newest, key < newest {
      kind = \.top
    } else if let oldest = bounds.oldest, key < oldest {
      kind = \.late
    } else {
      guard !closed else { return }
      guard order.count < rowCap else {
        closed = true
        update.appendsGap = true
        return
      }
      kind = \.appended
    }
    post.profile = profiles[post.author]?.profile
    post = withCard(withKnownResults(post), batch: batch)
    posts[post.id] = post
    order.insert(key, at: insertionIndex(key))
    if newestAccepted.map({ key < $0 }) ?? true { newestAccepted = key }
    if oldestAccepted.map({ $0 < key }) ?? true { oldestAccepted = key }
    update[keyPath: kind].append(post.id)
  }

  /// A new post's card: its stored note (or one of the same ingest), else the last lookup's end, waiting for the note.
  private mutating func withCard(_ post: HomePost, batch: [EventID: Event]) -> HomePost {
    guard let card = post.card else { return post }
    if targets[card.id] == nil, let note = batch[card.id] { storeNote(note) }
    if let note = targets[card.id] { return filled(post, with: note) }
    var post = post
    post.card?.state = cardEnds[card.id] ?? .loading
    waitingCards[card.id, default: []].insert(post.id)
    return post
  }

  /// A note that replies to another note (NIP-10 `e` tags, marked or positional).
  static func isReply(_ event: Event) -> Bool {
    event.kind == 1 && ThreadReferences(tags: event.tags).isReply
  }

  /// Where `key` goes in `order` (binary search).
  private func insertionIndex(_ key: HomeOrder) -> Int {
    var low = 0
    var high = order.count
    while low < high {
      let middle = (low + high) / 2
      if order[middle] < key { low = middle + 1 } else { high = middle }
    }
    return low
  }

  // MARK: Deletions

  private mutating func applyDeletion(_ event: Event, _ update: inout HomeUpdate, _ resolved: inout Set<EventID>) {
    for tag in event.tags where tag.name == "e" {
      guard let id = tag.value.flatMap(EventID.init(hex:)) else { continue }
      deletions[id, default: []].insert(event.pubkey)
      deleteTarget(id, by: event.pubkey, &resolved)
      guard let post = posts[id], post.author == event.pubkey, !removed.contains(id) else { continue }
      removed.insert(id)
      lingering[id] = post.order
      if let index = order.firstIndex(of: post.order) { order.remove(at: index) }
      update.removed.append(id)
    }
  }

  /// A stored note that cards show, deleted by its author: every card of it shows that instead of the text (a
  /// content-only resolve: the card keeps its height). A deletion by anyone else changes nothing.
  private mutating func deleteTarget(_ id: EventID, by author: PublicKey, _ resolved: inout Set<EventID>) {
    guard let note = targets[id], note.author == author, !note.isDeleted else { return }
    let deleted = HomeRepostedNote.deleted(by: author, profile: note.profile, kind: note.kind)
    targets[id] = deleted
    for (postID, post) in posts where !removed.contains(postID) && post.card?.id == id && post.card?.note != nil {
      posts[postID] = filled(post, with: deleted)
      resolved.insert(postID)
    }
  }

  // MARK: Resolves

  private mutating func applyProfile(_ event: Event, _ resolved: inout Set<EventID>) {
    let key = HomeOrder(createdAt: event.createdAt, id: event.id)
    if let known = profiles[event.pubkey], !(key < known.order) { return }
    guard let metadata = ProfileMetadata(event: event) else { return }
    let profile = HomeProfile(metadata, emoji: event.customEmojiByShortcode.mapValues(\.imageURL))
    profiles[event.pubkey] = (key, profile)
    for (id, post) in posts where !removed.contains(id) {
      if post.author == event.pubkey {
        var updated = post
        updated.profile = profile
        posts[id] = withKnownResults(updated)
        resolved.insert(id)
      }
      if let note = post.card?.note, note.author == event.pubkey, let current = posts[id] {
        posts[id] = filled(current, with: note)
        resolved.insert(id)
      }
    }
    for (id, note) in targets where note.author == event.pubkey { targets[id]?.profile = profile }
  }

  /// A stored note that accepted posts' cards wait for: they show it.
  private mutating func applyNote(_ event: Event, _ resolved: inout Set<EventID>) {
    storeNote(event)
    guard let note = targets[event.id], let waiting = waitingCards.removeValue(forKey: event.id) else { return }
    for id in waiting.sorted() {
      guard let post = posts[id] else { continue }
      posts[id] = filled(post, with: note)
      resolved.insert(id)
    }
  }

  /// Keeps a stored note for the cards that show it, deleted when its author's deletion is known. Any kind: one the
  /// card does not draw shows as unsupported.
  private mutating func storeNote(_ event: Event) {
    guard targets[event.id] == nil else { return }
    cardEnds[event.id] = nil
    targets[event.id] =
      deletions[event.id]?.contains(event.pubkey) == true
      ? .deleted(by: event.pubkey, kind: event.kind)
      : HomeRepostedNote(
        author: event.pubkey, text: event.kind == 1 ? HomeText(event: event).text : "",
        contentWarning: event.contentWarning.map { $0.reason ?? "" }, kind: event.kind)
  }

  /// The post with its card showing `note` and its author's known profile; a repost's body carries it too when the
  /// card draws it (a kind 1).
  private func filled(_ post: HomePost, with note: HomeRepostedNote) -> HomePost {
    var post = post
    let shown = withProfile(note)
    post.card?.state = .note(shown)
    if case .repost(let target, let targetAuthor, _) = post.body, shown.isSupported {
      post.body = .repost(target: target, targetAuthor: targetAuthor, note: shown)
    }
    return post
  }

  private func withProfile(_ note: HomeRepostedNote) -> HomeRepostedNote {
    var note = note
    note.profile = profiles[note.author]?.profile
    return note
  }

  // MARK: Lookups

  /// A by-id lookup ended without these notes (decision 0002, "Resolvers"): the cards that wait for them show "not
  /// found" (every relay asked answered without it) or "failed" (any other end), at the card's height. A note stored
  /// later still fills them. The end is kept for posts accepted later, until the note is stored. Returns the posts
  /// whose card changed, in timeline order.
  public mutating func notesEnded(notFound: Set<EventID>, failed: Set<EventID>) -> [EventID] {
    var changed = Set<EventID>()
    let ends: [(Set<EventID>, HomeCardNote.State)] = [(notFound, .notFound), (failed.subtracting(notFound), .failed)]
    for (ids, state) in ends {
      for id in ids where targets[id] == nil {
        cardEnds[id] = state
        for postID in waitingCards[id] ?? [] where posts[postID]?.card?.state != state {
          posts[postID]?.card?.state = state
          changed.insert(postID)
        }
      }
    }
    return changed.filter { !isRemoved($0) }.sorted { order(of: $0) < order(of: $1) }
  }
}
