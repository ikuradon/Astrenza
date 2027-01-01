import NostrKit

/// What the row of a profile's pinned post draws beside the post: another post in it, or the line for the other pins
/// coming or going, changes its height.
public struct HomePinLayout: Hashable, Sendable {
  public let note: PostName?
  public let hasMore: Bool
}

/// The pinned post above a profile's posts (docs/spec.md, "Profile"). It draws its note as a repost draws its target, so
/// every rule that reaches one reaches it: profiles, pictures, cards, deletions, mutes. It is no post of the list: its
/// row has an id and a place of its own, `order` does not have it, and the post stands in its own place too.
extension HomeMaterializer {
  /// Its row, below the profile's header and above every post.
  public static let pinRow: EventID = {
    let hex = String(repeating: "0", count: 63) + "1"
    guard let id = EventID(hex: hex) else { preconditionFailure("the pinned post's row") }
    return id
  }()

  /// `event` is the pinned post now, with `more` others behind it. `context` and `muted` as for `ingest`.
  public mutating func pin(
    _ event: Event, more: Int, context: [Event] = [], muted: Set<EventID>? = nil
  ) -> HomeUpdate {
    take(muted, on: context + [event])
    var update = HomeUpdate()
    var resolved = Set<EventID>()
    let batch = applyContext(context + [event], &update, &resolved)
    let before = posts[Self.pinRow]
    if before?.repostTarget != .id(event.id) {
      unpin()
      var row = HomePost(
        id: Self.pinRow, author: event.pubkey, createdAt: .max, text: "",
        body: .repost(target: .id(event.id), targetAuthor: event.pubkey, post: nil), card: HomeCardNote(id: event.id))
      let muted = isMuted(row)
      if muted { row.mute = .collapsed }
      if !muted || collapsesMuted { posts[row.id] = withCard(withKnownProfiles(row), row: row.id, batch: batch) }
    }
    posts[Self.pinRow]?.morePins = more
    if posts[Self.pinRow] != before { resolved.insert(Self.pinRow) }
    finish(&update, resolved)
    return update
  }

  /// No post is pinned any more; whether one was.
  @discardableResult
  public mutating func unpin() -> Bool {
    guard let post = posts.removeValue(forKey: Self.pinRow) else { return false }
    stopWaiting(post)
    return true
  }

  /// The notes that the cards and the reply lines of `post` waited for do not come to it any more.
  mutating func stopWaiting(_ post: HomePost) {
    let shown = post.repostedPost
    let answered = [post.answered, shown?.answered].compactMap { $0.map { PostName.id($0.id) } }
    for note in [post.card?.name, shown?.card?.name].compactMap(\.self) + answered {
      waitingCards[note]?.remove(post.id)
      if waitingCards[note]?.isEmpty == true { waitingCards[note] = nil }
    }
  }
}

extension HomePost {
  var pinLayout: HomePinLayout? { morePins.map { HomePinLayout(note: repostTarget, hasMore: $0 > 0) } }
}
