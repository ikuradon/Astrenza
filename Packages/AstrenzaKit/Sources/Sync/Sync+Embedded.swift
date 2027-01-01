import NostrKit
import StoreCore
import SyncCore

// The post a repost carries in itself (NIP-18; decision 0002, "Reposts"). Whoever reposts can write anything there, so
// it is looked at last, and then like an event of a relay's.
extension Sync {
  /// Stores the posts no relay had that a repost of them carries, and returns those that are new to the store.
  ///
  /// `missing`: the notes a relay answered for, which was asked for their author's deletion of them at the same time.
  /// Without such an answer nothing is taken: nobody could say that the post still stands.
  func takeEmbedded(_ missing: [PostName: NoteHints]) -> [Event] {
    let carriers = Set(missing.values.flatMap(\.referencing)).sorted()
    guard !carriers.isEmpty,
      let reposts = try? store.events(matching: Filter(ids: carriers, kinds: Repost.kinds.sorted()))
    else { return [] }
    var taken: [EventID: VerifiedEvent] = [:]
    for repost in reposts {
      guard let post = Self.embedded(in: repost), taken[post.event.id] == nil,
        missing[.id(post.event.id)]?.author == post.event.pubkey
      else { continue }
      taken[post.event.id] = post
    }
    guard !taken.isEmpty, let deletions = try? store.deletions(of: Set(taken.keys), and: []) else { return [] }
    let standing = taken.values.filter { post in !deletions.contains { $0.deletes(post.event) } }
    // One that has ended is not stored either (NIP-40).
    guard let result = try? store.insert(standing, from: nil) else { return [] }
    return standing.map(\.event).filter { result.inserted.contains($0.id) }
  }

  /// The post a repost carries: the very one it names, with a valid id and signature, and none its author asks nobody
  /// else to spread (NIP-70). Not an article: the version carried may be an old one.
  private static func embedded(in event: Event) -> VerifiedEvent? {
    guard let repost = Repost(event: event), let target = repost.target, let post = try? repost.embeddedEvent(),
      post.id == target.id, NoteLookups.kinds.contains(post.kind), post.address == nil, !post.isProtected
    else { return nil }
    return VerifiedEvent(verifying: post)
  }
}
