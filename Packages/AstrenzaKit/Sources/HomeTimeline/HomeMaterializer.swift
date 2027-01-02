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
/// - A profile (kind 0) newer than the one known resolves every post of its author and every card of a note by them. The
///   first one known also resolves every post whose text mentions them; a newer one leaves the text, and so the row's
///   height, as it is.
///   A card's note (a quote's, a repost's target), once stored, resolves the post; until then the card shows the
///   lookup's end (`notesEnded(notFound:failed:)`). A card shows a deletion only by the stored note's author.
/// - A repost draws its stored target as a full post (`HomePost.Body.repost`), whose own profile, resolver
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
  /// Which of the authors' own posts are posts here (a profile's "Media" and "Reposts"): a repost is judged as one, never
  /// by the post it is about. `nil`: every one. Set before the first page.
  public var only: HomeCondition?
  /// Picture posts and comments are rows as well as notes: in a conversation, which goes through them.
  public var takesEveryPost = false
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
  /// What a content warning covers is open from the start in the posts taken from now on (`opened(_:)`). One in the list
  /// already stays as it is.
  public var opensWarnings = false
  /// Resolver results kept for later posts (`HomeResolved.swift`): the last verdict on each author's address, the pages.
  var nip05Verdicts: [PublicKey: (address: NIP05Address, verdict: NIP05Verdict)] = [:]
  var previews: [String: LinkPreview?] = [:]
  /// What is known of pictures (link preview and media pictures), by picture URL, kept like the pages.
  var pictures: [String: PictureFacts] = [:]
  /// Authors of stored deletion requests, by the id they name.
  var deletions: [EventID: Set<PublicKey>] = [:]
  var removed: Set<EventID> = []
  // Mutes, and what looks like spam (`HomeMaterializer+Mutes.swift`).
  var spam = ListedSpam()
  /// Muted posts are rows of one line (a conversation, a muted person's own profile), not left out.
  public var collapsesMuted = false
  /// The post a detail was opened for: it shows whatever is muted, and has a card for everything it quotes and links.
  public var alwaysShown: EventID?
  /// The posts that have its cards (`HomePost.opened(_:)`), in their order.
  public internal(set) var openedCards: [EventID] = []
  /// The notes judged muted, as last judged.
  var mutedNotes: Set<EventID> = []
  /// The muted people (`mute(_:)`): a reply names whom it answers before that post is stored to be judged.
  var mutedPeople: Set<PublicKey> = []
  /// The posts read and left out for a mute.
  public internal(set) var hidden: [EventID: HomeHiddenPost] = [:]
  /// As they are published: what rows draw is `profile(_:)`.
  var profiles: [PublicKey: (order: HomeOrder, profile: HomeProfile)] = [:]
  /// The names the user gave people (`name(_:)`).
  var petnames = Petnames.none
  /// Accepted posts by the note their card waits for (a quote, a repost's target, the quote of a repost's target), or
  /// the line that says what they answer.
  var waitingCards: [PostName: Set<EventID>] = [:]
  /// Which version of an article those that name one show.
  var articles = HomeArticleVersions()
  /// Stored notes that cards and reply lines show, by id; of an article only its newest version.
  var targets: [EventID: HomeRepostedNote] = [:]
  /// Those among `targets` that are drawn, as posts: what a repost, a quote card and a reply line draw.
  var targetPosts: [EventID: HomePost] = [:]
  /// How the last lookup of a note no card shows ended, for posts accepted later (memory only, like the verdicts).
  var cardEnds: [PostName: HomeCardNote.State] = [:]
  /// Which posts share a row, in a list about the posts of an account (`HomeMaterializer+Activity.swift`): every id that
  /// goes in or out is a row's then. `nil`: each post is a row.
  var activityRows: HomeActivityRows?

  public static let defaultRowCap = 500

  public init(
    authors: Set<PublicKey>?, rowCap: Int = Self.defaultRowCap, includesReplies: Bool = true,
    activityAccount: PublicKey? = nil, grouping: HomeActivityGrouping = .adjacent
  ) {
    (self.authors, self.rowCap, self.includesReplies) = (authors, rowCap, includesReplies)
    self.activityAccount = activityAccount
    activityRows = activityAccount.map { _ in HomeActivityRows(grouping: grouping) }
  }

  /// The post as shown now (its latest profile and reposted note); `nil` when it was never accepted or was removed.
  public func post(_ id: EventID) -> HomePost? {
    if let activityRows { return activityRows.rows[id].flatMap(drawn) }
    return removed.contains(id) ? nil : posts[id]
  }

  /// Whether an accepted post's card (a quote's or a repost's) waits for this note, or shows an older version of this
  /// article.
  public func waitsForCard(_ event: Event) -> Bool {
    if waitingCards[.id(event.id)] != nil { return true }
    guard let address = event.articleAddress else { return false }
    return waitingCards[.address(address)] != nil || articles.shown(.address(address)) != nil && articles.isNews(event)
  }

  public func isRemoved(_ id: EventID) -> Bool { removed.contains(id) }

  /// The source applied the removal of post `id` (its row left the list), or found it never had a row, whether its
  /// author deleted it or a mute leaves it out: the newest bound no longer holds it. With no post left to hold it, it
  /// falls back to the oldest bound, so a newer post is still a top insert.
  public mutating func removalApplied(_ id: EventID) {
    guard activityRows == nil else { return rowWent(id) }
    guard let key = lingering.removeValue(forKey: id) ?? hide(id), key == newestAccepted else { return }
    newestAccepted = ([order.first].compactMap { $0 } + lingering.values).min() ?? oldestAccepted
  }

  /// The profile known for `author`, with the name the user gave them.
  public func profile(_ author: PublicKey) -> HomeProfile? { petnames.profile(profiles[author]?.profile, of: author) }

  /// Who sent a zap is never masked: it is about money.
  func profile(ofAuthorOf post: HomePost) -> HomeProfile? {
    let profile = profile(post.author)
    return post.activity?.isZap == true ? profile?.unmasked : profile
  }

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
    let rows = (update.top + update.late + update.appended).sorted { place(of: $0) < place(of: $1) }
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
    return inRows(update)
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
    for event in all where waitingCards[.id(event.id)] != nil || event.articleAddress != nil {
      applyNote(event, batch: batch, &update, &resolved)
    }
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
      if activityRows == nil { lingering[id] = post.order }
      if let index = order.firstIndex(of: post.order) { order.remove(at: index) }
      update.removed.append(id)
    }
    for tag in event.tags where tag.name == "a" {
      guard let address = tag.value, let id = articles.delete(address, by: event.pubkey, at: event.createdAt) else {
        continue
      }
      deleteTarget(id, by: event.pubkey, &resolved)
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
    let profile = HomeProfile(metadata, of: event).following(profiles[event.pubkey]?.profile)
    profiles[event.pubkey] = (key, profile)
    showProfiles(renamesTexts: false, &resolved) { $0 == event.pubkey }
  }

  /// Everything held that shows something of the people meant shows their `profile(_:)` from now on. `renamesTexts`: also
  /// a text that names them already. Another name can wrap it anew, so the one of a newer profile, which nobody waits for,
  /// shows once the post is listed again.
  mutating func showProfiles(
    renamesTexts: Bool, _ resolved: inout Set<EventID>, of isMeant: (PublicKey) -> Bool
  ) {
    for id in posts.keys where !removed.contains(id) {
      guard var post = posts[id] else { continue }
      let changed = post.updatingShown { post in
        if isMeant(post.author) {
          post.profile = profile(ofAuthorOf: post)
          post = withKnownResults(post)
        }
        for person in post.mentions where isMeant(person) && (renamesTexts || post.mentionNames[person] == nil) {
          post.mentionNames[person] = profile(person)?.mentionName
        }
        if var note = post.card?.note, isMeant(note.author) {
          note.profile = profile(note.author)
          post.card?.state = .note(note)
        }
        if renamesTexts { post.card?.masksPeople = petnames.mask != nil }
        if let person = post.answered?.author, isMeant(person) { post.answered?.profile = profile(person) }
      }
      guard changed else { continue }
      posts[id] = post
      resolved.insert(id)
    }
    for (id, note) in targets where isMeant(note.author) {
      let profile = profile(note.author)
      targets[id]?.profile = profile
    }
  }

  /// A stored note that accepted posts' cards wait for: they show it. A newer version of an article takes the place of
  /// the one before in every card.
  private mutating func applyNote(
    _ event: Event, batch: [EventID: Event], _ update: inout HomeUpdate, _ resolved: inout Set<EventID>
  ) {
    let address = event.articleAddress
    let former = address.flatMap { articles.shown(.address($0)) }
    storeNote(event)
    let shown = articles.shown(event.id)
    var waiting = waitingCards.removeValue(forKey: .id(event.id)) ?? []
    if let address { waiting.formUnion(waitingCards.removeValue(forKey: .address(address)) ?? []) }
    if let former, former != shown { waiting.formUnion(posts.keys) }
    guard let note = targets[shown] else { return }
    for id in waiting.sorted() {
      guard let post = posts[id], let updated = refilled(post, showing: shown, with: note, batch: batch) else {
        continue
      }
      posts[id] = updated
      resolved.insert(id)
      // A row dimmed already waits for the pull.
      let isAbout = updated.repostTarget.flatMap(articles.shown) == shown || updated.activity != nil
      if isAbout, updated.mute == .none, isLeftOut(id) { update.muted.append(id) }
    }
  }
}
