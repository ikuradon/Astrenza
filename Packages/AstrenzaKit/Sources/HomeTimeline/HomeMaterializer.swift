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
/// top inserts are held during a momentum and counted as unread, late inserts and removals wait under R11, an append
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
  /// Accepted posts whose content changed (an author's profile, a card's note); a change of a row's layout among them
  /// (a repost's stored target, a quote card's note, `HomeRowLayout`) is a declared height change.
  public var resolved: [EventID] = []
  /// Reposts whose target was stored after them and is muted: they never draw it, and leave like a removed post.
  public var muted: [EventID] = []
  /// Posts a read of an unloaded part brought (`applyRead(of:page:context:reachedEnd:remaining:)`), newest first: they
  /// join the stretch next to the end the read loaded.
  public var loaded: [EventID] = []
  /// A post landed in the span, or a deletion named a post this window does not hold while a span exists: the span's
  /// counts are read again. Changes no row.
  public var spanTouched = false
  /// A post landed below the lowest stretch while the tail is unloaded (or closed it): the end reads it. Changes no row.
  public var tailTouched = false

  public init() {}

  /// The update changes no row (`spanTouched` and `tailTouched` change none).
  public var isEmpty: Bool {
    top.isEmpty && late.isEmpty && appended.isEmpty && !appendsGap && removed.isEmpty && resolved.isEmpty
      && loaded.isEmpty && muted.isEmpty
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
/// - The window has a shape (`HomeWindowShape`): one stretch from the first page, or from a window read the top
///   stretch, one span of stored posts no read loaded and the lower stretch. A post landing in the span, or below the
///   lowest stretch while the tail is unloaded, gets no row; while a read of that part runs it parks until the read
///   applies (`beginRead(of:end:)`, `applyRead(of:page:context:reachedEnd:remaining:)`, `failRead(of:)`).
/// - A deletion (kind 5) removes a post only when its author wrote the post (NIP-09); only stored deletions are fed
///   here, and a deletion stored before its post keeps that post out.
/// - A profile (kind 0) newer than the one known resolves every post of its author, every post whose text mentions
///   them and every card of a note by them.
///   A card's note (a quote's, a repost's target), once stored, resolves the post; until then the card shows the
///   lookup's end (`notesEnded(notFound:failed:)`). A card shows a deletion only by the stored note's author.
/// - A repost draws its stored kind 1 target as a full post (`HomePost.Body.repost`), whose own profile, resolver
///   results and quote card are kept like a post's; every rule that reaches a post reaches it too. So does every rule
///   reach the note a quote card draws (`HomeCardNote.post`), a row's or a repost's target's.
public struct HomeMaterializer: Sendable {
  /// Whose notes are posts; `nil`: anyone's (a conversation is not made of the people one follows).
  public let authors: Set<PublicKey>?
  /// Rows of the window before it closes with a gap row.
  public var rowCap: Int
  /// Notes that reply to another note (NIP-10) are posts; false: they are left out (a profile's "Posts" tab, decision
  /// 0002 "Profiles"). Reposts are never replies.
  public let includesReplies: Bool
  /// The account whose posts the rows are about (Mentions): reposts and reactions are rows of their own
  /// (`HomePost.Body.activity`). `nil`: reactions are ignored, and a repost shows the post.
  public let activityAccount: PublicKey?
  /// Accepted posts, in timeline order.
  public internal(set) var order: [HomeOrder] = []
  /// The window's stretches, its span and its tail, with their read cursors (`HomeWindowShape`).
  public internal(set) var shape = HomeWindowShape()
  /// The accepted bounds: the newest accepted post that is or can still be shown (removed ones included until their
  /// removal applied), the top stretch's live upper edge; and the oldest post ever accepted, which the tail faces. The
  /// read cursors (`shape`) are apart from them: a read moves its cursor by every post it returned.
  var newestAccepted: HomeOrder?
  var oldestAccepted: HomeOrder?
  /// Removed posts whose rows may still be shown (their removal has not applied yet), by id.
  private var lingering: [EventID: HomeOrder] = [:]
  #if DEBUG
    /// A deliberate break for the real-data workload: the bounds follow deletions (the removed post's row may still
    /// be shown).
    public var boundsFollowDeletions = false
    /// A deliberate break of the window's reads, for the package tests (`HomeWindowMutant`).
    public var windowMutant: HomeWindowMutant?
  #endif
  var posts: [EventID: HomePost] = [:]
  /// Resolver results kept for later posts (`HomeResolved.swift`): the last verdict on each author's address, the pages.
  var nip05Verdicts: [PublicKey: (address: NIP05Address, verdict: NIP05Verdict)] = [:]
  var previews: [String: LinkPreview?] = [:]
  /// The sizes of pictures as they loaded (link preview and media pictures), by picture URL, kept like the pages.
  var pictureSizes: [String: PictureSize] = [:]
  /// Authors of stored deletion requests, by the id they name.
  var deletions: [EventID: Set<PublicKey>] = [:]
  var removed: Set<EventID> = []
  // Mutes, and what looks like spam (`HomeMaterializer+Mutes.swift`).
  var spam = ListedSpam()
  /// Muted posts are rows of one line (a conversation, a muted person's own profile), not left out.
  public var collapsesMuted = false
  /// The post that shows whatever is muted: the one a detail was opened for.
  public var alwaysShown: EventID?
  /// The notes judged muted, as last judged.
  var mutedNotes: Set<EventID> = []
  /// The posts read and left out for a mute.
  public internal(set) var hidden: [EventID: HomeHiddenPost] = [:]
  var profiles: [PublicKey: (order: HomeOrder, profile: HomeProfile)] = [:]
  /// Accepted posts by the note their card waits for (a quote, a repost's target, the quote of a repost's target).
  var waitingCards: [EventID: Set<EventID>] = [:]
  /// Stored notes that cards show, by id.
  var targets: [EventID: HomeRepostedNote] = [:]
  /// The stored kind 1 notes among `targets` that their authors did not delete, as posts: what a repost draws.
  private var targetPosts: [EventID: HomePost] = [:]
  /// How the last lookup of a note no card shows ended, for posts accepted later (memory only, like the verdicts).
  var cardEnds: [EventID: HomeCardNote.State] = [:]

  public static let defaultRowCap = 500

  public init(
    authors: Set<PublicKey>?, rowCap: Int = Self.defaultRowCap, includesReplies: Bool = true,
    activityAccount: PublicKey? = nil
  ) {
    (self.authors, self.rowCap, self.includesReplies) = (authors, rowCap, includesReplies)
    self.activityAccount = activityAccount
  }

  /// The post as shown now (its latest profile and reposted note); `nil` when it was never accepted or was removed.
  public func post(_ id: EventID) -> HomePost? {
    removed.contains(id) ? nil : posts[id]
  }

  /// Whether an accepted post's card (a quote's or a repost's) waits for this note.
  public func waitsForCard(_ id: EventID) -> Bool { waitingCards[id] != nil }

  public func isRemoved(_ id: EventID) -> Bool { removed.contains(id) }

  /// The source applied the removal of post `id` (its row left the list), or found it never had a row, whether its
  /// author deleted it or a mute leaves it out: the newest bound no longer holds it. With no post left to hold it, it
  /// falls back to the oldest bound, so a newer post is still a top insert.
  public mutating func removalApplied(_ id: EventID) {
    guard let key = lingering.removeValue(forKey: id) ?? hide(id), key == newestAccepted else { return }
    newestAccepted = ([order.first].compactMap { $0 } + lingering.values).min() ?? oldestAccepted
  }

  /// The profile known for `author`.
  public func profile(_ author: PublicKey) -> HomeProfile? { profiles[author]?.profile }

  /// The first page: `page` holds the stored page (newest first, as the store lists it) and `context` what showing it
  /// needs from the store (`ingest(_:context:)`). `cut`: the page reached its limit, so older posts exist in the store
  /// and the window closes below it. Returns the rows in order.
  ///
  /// The page is the window's first read: the stretch's lower read cursor is the oldest post it returned, accepted or
  /// not, or the last post appended when the row cap closed the window inside it.
  public mutating func start(
    _ page: [Event], context: [Event] = [], cut: Bool, muted: Set<EventID>? = nil
  ) -> [HomeRow] {
    let update = ingest(page, context: context, muted: muted)
    if cut { shape.tail.state = .unloaded }
    shape.top.lower = update.appendsGap ? oldestAccepted : readCursor(page, toward: .older) ?? oldestAccepted
    let rows = (update.top + update.late + update.appended).sorted { order(of: $0) < order(of: $1) }
    return rows.map(HomeRow.post) + (closed ? [.gap] : [])
  }

  /// `events`: what the store inserted (any kinds, in any order; others are ignored); its notes and reposts of the home
  /// authors are posts. `context`: what the store already held for showing them, read alongside (stored deletions,
  /// profiles and the notes cards show). Context is applied as deletions, profiles and cards only, never as a post: a
  /// card's note by a home author can be far older than the window, and shown as a row of its own it would sit out of
  /// place and move the window's older bound, so later older pages would wait as late inserts. Deletions apply first,
  /// then profiles, then the notes of cards, then posts (whose cards take a note of the same ingest). `muted`: the
  /// muted ones among all of them, `nil` when nobody judged them.
  public mutating func ingest(
    _ events: [Event], context: [Event] = [], muted: Set<EventID>? = nil
  ) -> HomeUpdate {
    take(muted, on: events + context)
    var update = HomeUpdate()
    var resolved = Set<EventID>()
    let batch = applyContext(
      context.isEmpty ? events : context + events, touching: Set(events.lazy.map(\.id)), &update, &resolved)
    let bounds = classificationBounds()
    for event in candidates(events) {
      accept(event, bounds: bounds, batch: batch, &update)
    }
    finish(&update, resolved)
    return update
  }

  /// Deletions apply first, then profiles, then the notes of cards; returns the events a post's card can take a note
  /// from, by id. `touching`: the events the store just inserted; a deletion among them that names a post this window
  /// does not hold touches the span (its count is read again), while one read as context was stored before and
  /// counted already.
  mutating func applyContext(
    _ all: [Event], touching: Set<EventID> = [], _ update: inout HomeUpdate, _ resolved: inout Set<EventID>
  ) -> [EventID: Event] {
    for event in all where event.kind == 5 {
      applyDeletion(event, touchesSpan: touching.contains(event.id), &update, &resolved)
    }
    for event in all where event.kind == 0 { applyProfile(event, &resolved) }
    let batch = Dictionary(all.lazy.filter { $0.kind != 0 && $0.kind != 5 }.map { ($0.id, $0) }) { first, _ in first }
    for event in all where waitingCards[event.id] != nil { applyNote(event, batch: batch, &update, &resolved) }
    return batch
  }

  /// The notes and reposts of the home authors among `events`, in timeline order.
  func candidates(_ events: [Event]) -> [Event] {
    events.filter { isRow($0.kind) && (authors?.contains($0.pubkey) ?? true) }.sorted {
      HomeOrder(createdAt: $0.createdAt, id: $0.id) < HomeOrder(createdAt: $1.createdAt, id: $1.id)
    }
  }

  /// The resolves of an update: accepted posts whose content changed and that it does not insert.
  func finish(_ update: inout HomeUpdate, _ resolved: Set<EventID>) {
    let inserted = Set(update.top + update.late + update.appended + update.loaded)
    update.resolved = resolved.filter { !inserted.contains($0) && !removed.contains($0) && posts[$0] != nil }
      .sorted { order(of: $0) < order(of: $1) }
  }

  func order(of id: EventID) -> HomeOrder {
    posts[id].map(\.order) ?? HomeOrder(createdAt: .min, id: id)
  }

  // MARK: Posts

  /// A new post's card: its stored note (or one of the same ingest), else the last lookup's end, waiting for the note
  /// under `row` (the post's id, or for a repost's target the repost's).
  mutating func withCard(_ post: HomePost, row: EventID, batch: [EventID: Event]) -> HomePost {
    guard let card = post.card else { return post }
    if targets[card.id] == nil, let note = batch[card.id] { storeNote(note) }
    if let note = targets[card.id] { return filled(post, with: note, batch: batch) }
    var post = post
    post.card?.state = cardEnds[card.id] ?? .loading
    waitingCards[card.id, default: []].insert(row)
    return post
  }

  // MARK: Deletions

  private mutating func applyDeletion(
    _ event: Event, touchesSpan: Bool, _ update: inout HomeUpdate, _ resolved: inout Set<EventID>
  ) {
    for tag in event.tags where tag.name == "e" {
      guard let id = tag.value.flatMap(EventID.init(hex:)) else { continue }
      deletions[id, default: []].insert(event.pubkey)
      deleteTarget(id, by: event.pubkey, &resolved)
      if touchesSpan, posts[id] == nil, shape.span != nil { update.spanTouched = true }
      guard let post = posts[id], post.author == event.pubkey, !removed.contains(id) else { continue }
      removed.insert(id)
      lingering[id] = post.order
      if let index = order.firstIndex(of: post.order) { order.remove(at: index) }
      update.removed.append(id)
    }
  }

  /// A stored note that cards show, deleted by its author: every card of it shows that instead of the text (a quote
  /// card that drew the note shrinks to its small card, and a repost that drew it as a post draws its placeholder, each
  /// a declared change of the row's layout). A deletion by anyone else changes nothing.
  private mutating func deleteTarget(_ id: EventID, by author: PublicKey, _ resolved: inout Set<EventID>) {
    guard let note = targets[id], note.author == author, !note.isDeleted else { return }
    let deleted = HomeRepostedNote.deleted(by: author, profile: note.profile, kind: note.kind)
    targets[id] = deleted
    targetPosts[id] = nil
    for (postID, post) in posts where !removed.contains(postID) {
      guard let updated = refilled(post, showing: id, with: deleted, batch: [:]) else { continue }
      posts[postID] = updated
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
    for id in posts.keys where !removed.contains(id) {
      guard var post = posts[id] else { continue }
      let changed = post.updatingShown { post in
        if post.author == event.pubkey {
          post.profile = profile
          post = withKnownResults(post)
        }
        if post.mentions.contains(event.pubkey) { post.mentionNames[event.pubkey] = profile.mentionName }
        if var note = post.card?.note, note.author == event.pubkey {
          note.profile = profile
          post.card?.state = .note(note)
        }
      }
      guard changed else { continue }
      posts[id] = post
      resolved.insert(id)
    }
    for (id, note) in targets where note.author == event.pubkey { targets[id]?.profile = profile }
  }

  /// A stored note that accepted posts' cards wait for: they show it.
  private mutating func applyNote(
    _ event: Event, batch: [EventID: Event], _ update: inout HomeUpdate, _ resolved: inout Set<EventID>
  ) {
    storeNote(event)
    guard let note = targets[event.id], let waiting = waitingCards.removeValue(forKey: event.id) else { return }
    for id in waiting.sorted() {
      guard let post = posts[id], let updated = refilled(post, showing: event.id, with: note, batch: batch) else {
        continue
      }
      posts[id] = updated
      resolved.insert(id)
      // A row dimmed already waits for the pull.
      let isAbout = updated.repostTarget == event.id || updated.activity != nil
      if isAbout, updated.mute == .none, leaves(id) { update.muted.append(id) }
    }
  }

  /// `post` with every card of note `id` it shows (its own, or its repost target's quote card) showing `note`; `nil`
  /// when it shows no card of that note.
  private mutating func refilled(
    _ post: HomePost, showing id: EventID, with note: HomeRepostedNote, batch: [EventID: Event]
  ) -> HomePost? {
    if post.card?.id == id { return filled(post, with: note, batch: batch) }
    guard case .repost(let target, let targetAuthor, var shown?) = post.body, shown.card?.id == id else { return nil }
    shown = filled(shown, with: note, batch: batch)
    var post = post
    post.body = .repost(target: target, targetAuthor: targetAuthor, post: shown)
    return post
  }

  /// Keeps a stored note for the cards that show it, deleted when its author's deletion is known. Any kind: one the
  /// card does not draw shows as unsupported. A kind 1 not deleted is kept as a post too, for the reposts that draw it.
  private mutating func storeNote(_ event: Event) {
    guard targets[event.id] == nil else { return }
    cardEnds[event.id] = nil
    guard deletions[event.id]?.contains(event.pubkey) != true else {
      targets[event.id] = .deleted(by: event.pubkey, kind: event.kind)
      return
    }
    let post = event.kind == 1 ? HomePost(event: event) : nil
    targetPosts[event.id] = post
    targets[event.id] = HomeRepostedNote(
      author: event.pubkey, text: post?.text ?? "", contentWarning: event.contentWarning.map { $0.reason ?? "" },
      kind: event.kind)
  }

  /// The post with its card showing `note` and its author's known profile. A repost draws the note as a post when it
  /// is a kind 1 not deleted (`shownTarget`), else its placeholder; a quote card draws it as its `post`
  /// (`quotedPost`), else its small card. A muted note is never drawn (`withholds`): the card says so.
  mutating func filled(_ post: HomePost, with note: HomeRepostedNote, batch: [EventID: Event]) -> HomePost {
    var post = post
    let shown = withProfile(note)
    guard let card = post.card else { return post }
    let withheld = !shown.isDeleted && withholds(card.id, in: post)
    post.card?.state = withheld ? .muted : .note(shown)
    post.card?.isDimmed = false
    let drawable = shown.isSupported && !shown.isDeleted && !withheld
    if case .repost(let target, let targetAuthor, _) = post.body {
      let drawn = drawable ? shownTarget(card.id, of: post.id, batch) : nil
      post.body = .repost(target: target, targetAuthor: targetAuthor, post: drawn)
    } else {
      post.card?.post = drawable ? quotedPost(card.id) : nil
    }
    return post
  }

  /// The stored note `id` as a quote card draws it: with its author's known profile and the resolver results known for
  /// it, and no card of its own (its quote is one line, never looked up).
  private func quotedPost(_ id: EventID) -> HomePost? {
    guard var post = targetPosts[id] else { return nil }
    post = withKnownProfiles(post)
    post.card = nil
    return withKnownResults(post)
  }

  /// The stored target `id` as repost `repost` draws it: with its author's known profile, the resolver results known
  /// for it, and its quote card (which waits under the repost while its note is not stored).
  private mutating func shownTarget(_ id: EventID, of repost: EventID, _ batch: [EventID: Event]) -> HomePost? {
    guard let post = targetPosts[id] else { return nil }
    return withCard(withKnownResults(withKnownProfiles(post)), row: repost, batch: batch)
  }

  private func withProfile(_ note: HomeRepostedNote) -> HomeRepostedNote {
    var note = note
    note.profile = profiles[note.author]?.profile
    return note
  }
}
