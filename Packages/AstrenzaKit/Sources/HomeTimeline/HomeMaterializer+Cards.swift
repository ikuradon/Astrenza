import NostrKit

/// The cards of the posts and the lines that say what a reply answers: a stored note fills them, whenever it comes.
extension HomeMaterializer {
  /// The stored note a card or a line of this name shows.
  func target(_ name: PostName) -> HomeRepostedNote? { articles.shown(name).flatMap { targets[$0] } }

  /// A new post's card: its stored note (or one of the same ingest), else the last lookup's end, waiting for the note
  /// under `row` (the post's id, or for a repost's target the repost's). And the post a reply answers, in the same way.
  mutating func withCard(_ post: HomePost, row: EventID, batch: [EventID: Event]) -> HomePost {
    var post = withAnswered(post, row: row, batch: batch)
    guard let card = post.card else { return post }
    // An article of the batch is kept already (`applyContext`).
    if target(card.name) == nil, let note = card.name.id.flatMap({ batch[$0] }) { storeNote(note) }
    if let note = target(card.name) { return filled(post, with: note, batch: batch) }
    post.card?.state = cardEnds[card.name] ?? .loading
    waitingCards[card.name, default: []].insert(row)
    return post
  }

  /// `post` with every card of note `id` it shows (its own, or its repost target's quote card) and every reply line of
  /// it showing `note`; `nil` when it shows none of that note.
  mutating func refilled(
    _ post: HomePost, showing id: EventID, with note: HomeRepostedNote, batch: [EventID: Event]
  ) -> HomePost? {
    var filling: HomePost?
    if post.answered.map({ articles.shown($0.id) }) == id { filling = answering(post, with: note) }
    if post.card.flatMap({ articles.shown($0.name) }) == id { return filled(filling ?? post, with: note, batch: batch) }
    guard case .repost(let target, let targetAuthor, let shown?) = post.body,
      let drawn = refilled(shown, showing: id, with: note, batch: batch)
    else { return filling }
    filling = post
    filling?.body = .repost(target: target, targetAuthor: targetAuthor, post: drawn)
    return filling
  }

  /// Keeps a stored note for the cards that show it, deleted when its author's deletion is known. Any kind: one the
  /// card does not draw shows as unsupported. One it draws is kept as a post too, for the reposts that draw it.
  mutating func storeNote(_ event: Event) {
    guard targets[event.id] == nil else { return }
    if let address = event.articleAddress {
      let former = articles.shown(.address(address))
      // An older version shows as the newest: only its id is new.
      guard articles.take(event, of: address) else { return }
      if let former { (targets[former], targetPosts[former]) = (nil, nil) }
      cardEnds[.address(address)] = nil
    }
    cardEnds[.id(event.id)] = nil
    guard deletions[event.id]?.contains(event.pubkey) != true, !articles.isDeleted(event) else {
      targets[event.id] = .deleted(by: event.pubkey, kind: event.kind)
      return
    }
    let post = event.isDrawnAsPost ? HomePost(event: event) : nil
    targetPosts[event.id] = post
    targets[event.id] = HomeRepostedNote(
      author: event.pubkey, text: post?.text ?? "", contentWarning: event.contentWarning.map { $0.reason ?? "" },
      kind: event.kind)
  }

  /// The post with its card showing `note` and its author's known profile. A repost draws the note as a post when its
  /// kind is drawn and it is not deleted (`shownTarget`), else its placeholder; a quote card draws it as its `post`
  /// (`quotedPost`), else its small card. A muted note is never drawn (`withholds`): the card says so.
  mutating func filled(_ post: HomePost, with note: HomeRepostedNote, batch: [EventID: Event]) -> HomePost {
    var post = post
    let shown = withProfile(note)
    guard let id = post.card.flatMap({ articles.shown($0.name) }) else { return post }
    let withheld = !shown.isDeleted && withholds(id, in: post)
    post.card?.state = withheld ? .muted : .note(shown)
    post.card?.isDimmed = false
    post.card?.masksPeople = petnames.mask != nil
    let drawable = shown.isSupported && !shown.isDeleted && !withheld
    if case .repost(let target, let targetAuthor, _) = post.body {
      let drawn = drawable ? shownTarget(id, of: post.id, batch) : nil
      post.body = .repost(target: target, targetAuthor: targetAuthor, post: drawn)
    } else {
      post.card?.post = drawable ? quotedPost(id) : nil
      if opensWarnings, post.card?.post?.contentWarning != nil { post.card?.revealed = true }
    }
    return post
  }

  /// The stored note `id` as a quote card draws it: with its author's known profile and the resolver results known for
  /// it, and no card of its own (its quote is one line, never looked up) nor what it answers.
  private func quotedPost(_ id: EventID) -> HomePost? {
    guard var post = targetPosts[id] else { return nil }
    post = withKnownProfiles(post)
    (post.card, post.answered) = (nil, nil)
    return withKnownResults(post)
  }

  /// The stored target `id` as repost `repost` draws it: with its author's known profile, the resolver results known
  /// for it, and its quote card (which waits under the repost while its note is not stored).
  private mutating func shownTarget(_ id: EventID, of repost: EventID, _ batch: [EventID: Event]) -> HomePost? {
    guard let post = targetPosts[id] else { return nil }
    return withCard(withKnownResults(withKnownProfiles(opened(post))), row: repost, batch: batch)
  }

  private func withProfile(_ note: HomeRepostedNote) -> HomeRepostedNote {
    var note = note
    note.profile = profile(note.author)
    return note
  }
}
