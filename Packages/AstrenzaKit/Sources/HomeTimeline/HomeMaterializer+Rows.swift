import NostrKit

extension HomeMaterializer {
  /// A note that replies to another note (NIP-10 `e` tags, marked or positional).
  static func isReply(_ event: Event) -> Bool {
    event.kind == 1 && ThreadReferences(tags: event.tags).isReply
  }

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

  // MARK: Reveal

  /// The user revealed the content warning of the note row `id`'s quote card draws (its own, or its repost's target's):
  /// the card draws the note from now on in this list (one way). Returns the row when its card changed; a row without
  /// a covered quoted note changes nothing.
  public mutating func revealQuote(of id: EventID) -> [EventID] {
    guard !isRemoved(id), var post = posts[id] else { return [] }
    let changed = post.updatingShown { shown in
      guard shown.card?.post?.contentWarning != nil else { return }
      shown.card?.revealed = true
    }
    guard changed else { return [] }
    posts[id] = post
    return [id]
  }
}
