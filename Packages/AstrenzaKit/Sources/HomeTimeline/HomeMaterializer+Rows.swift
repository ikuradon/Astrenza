import NostrKit

extension HomeMaterializer {
  /// A note that replies to another note, by the rule a conversation is drawn by.
  static func isReply(_ event: Event) -> Bool { event.replyReferences != nil }

  /// Whether a post by one of the authors is one of this list's. One that is not moves the read cursors all the same.
  func isListed(_ event: Event) -> Bool {
    guard includesReplies || !Self.isReply(event) else { return false }
    return only.map { $0.judge(event, languages: Self.anyLanguage) == .fits } ?? true
  }

  /// `only` names no language, so nothing is asked of it.
  private static let anyLanguage = PostLanguages()

  /// Where `key` goes in `order` (binary search).
  func insertionIndex(_ key: HomeOrder) -> Int {
    var low = 0
    var high = order.count
    while low < high {
      let middle = (low + high) / 2
      if order[middle] < key { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// `post` with the stored profile of its author and the names of the people its text mentions.
  func withKnownProfiles(_ post: HomePost) -> HomePost {
    var post = post
    post.profile = profiles[post.author]?.profile
    for key in post.mentions { post.mentionNames[key] = profiles[key]?.profile.mentionName }
    return post
  }

  // MARK: Reveal

  /// `post` as a list takes it that shows what a content warning covers.
  func opened(_ post: HomePost) -> HomePost {
    guard opensWarnings, post.contentWarning != nil else { return post }
    var post = post
    post.isRevealed = true
    return post
  }

  /// The user tapped what stands for row `id`'s post: the line of a collapsed or folded post, or the content warning of
  /// its note or of the note its repost draws. One tap opens one of them, for good in this list: a muted post under a
  /// content warning shows the warning first. Returns the row when it changed.
  public mutating func revealPost(of id: EventID) -> [EventID] {
    guard !isRemoved(id), var post = posts[id] else { return [] }
    if post.mute.isOneLine {
      post.mute = .revealed
    } else if case .repost(let target, let targetAuthor, var shown?) = post.body, shown.isCovered {
      shown.isRevealed = true
      post.body = .repost(target: target, targetAuthor: targetAuthor, post: shown)
    } else if post.isCovered {
      post.isRevealed = true
    } else {
      return []
    }
    posts[id] = post
    return [id]
  }

  /// The user revealed the content warning of the note row `id`'s quote card draws (its own, or its repost's target's):
  /// the card draws the note from now on in this list (one way). Returns the row when its card changed; a row without
  /// a covered quoted note changes nothing.
  public mutating func revealQuote(of id: EventID) -> [EventID] {
    var changed = false
    // Whoever is the newest of a row later draws the same card.
    for id in activityRows?.rows[id]?.entries.map(\.order.id) ?? [id] where !isRemoved(id) {
      guard var post = posts[id] else { continue }
      let isRevealed = post.updatingShown { shown in
        guard shown.card?.post?.contentWarning != nil else { return }
        shown.card?.revealed = true
      }
      guard isRevealed else { continue }
      posts[id] = post
      changed = true
    }
    return changed ? [id] : []
  }
}

// MARK: Lookups
extension HomeMaterializer {
  /// A by-id lookup ended without these notes (decision 0002, "Resolvers"): the cards that wait for them show "not
  /// found" (every relay asked answered without it) or "failed" (any other end), in the card's placeholder (a quote's
  /// small card, a repost's placeholder). A note stored later still fills them. The end is kept for posts accepted
  /// later, until the note is stored. Returns the posts whose card changed, in timeline order.
  public mutating func notesEnded(notFound: Set<PostName>, failed: Set<PostName>) -> [EventID] {
    var changed = Set<EventID>()
    let ends: [(Set<PostName>, HomeCardNote.State)] = [(notFound, .notFound), (failed.subtracting(notFound), .failed)]
    for (names, state) in ends {
      for name in names where target(name) == nil {
        cardEnds[name] = state
        for postID in waitingCards[name] ?? [] {
          let updated = posts[postID]?.updatingShown { post in
            if post.card?.name == name { post.card?.state = state }
            if name == post.answered.map({ .id($0.id) }) { post.answered?.card.state = state }
          }
          if updated == true { changed.insert(postID) }
        }
      }
    }
    return changed.filter { !isRemoved($0) }.sorted { order(of: $0) < order(of: $1) }
  }
}
