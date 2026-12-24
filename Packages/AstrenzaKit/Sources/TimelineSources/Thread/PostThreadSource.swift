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
  /// The people drawn, the authors and those a text names: a newer profile of one changes a row.
  @ObservationIgnored private var people: Set<PublicKey> = []

  override func prepare(_ materializer: inout HomeMaterializer) {
    // A conversation keeps the place of a muted note: what answers it stands below it.
    materializer.collapsesMuted = true
  }

  override var drawn: [EventID] {
    thread.map { ($0.parents + [$0.opened] + $0.replies).map(\.id) } ?? []
  }

  /// The author of a listed note that is stored.
  public func author(of id: EventID) -> PublicKey? { read?.notes[id]?.pubkey }

  /// The name of a person whose profile is stored.
  func name(of person: PublicKey) -> String? { materializer.name(of: person) }

  /// The profiles of those the opened post and the replies say they answer.
  override var otherJobs: [ResolveJob] {
    (read?.named ?? []).filter { materializer.name(of: $0) == nil }.map(ResolveJob.profile)
  }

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
    return ConversationWalk.Stored(
      opened: post(thread.opened.id), start: thread.start.map(post),
      replies: thread.replies.lazy.map(\.id).filter { read.notes[$0] != nil }.map(post), isCut: thread.isCut,
      missing: thread.wantedInOrder)
  }

  // MARK: The store

  public func take(_ read: PostThreadRead) {
    guard read.number > self.read?.number ?? 0 else { return }
    self.read = read
    materializer.alwaysShown = read.thread.opened.id
    let events = Array(read.notes.values)
    let drawn = materializer
    _ = materializer.judged(read.muted.ids, among: Set((events + read.context).map(\.id))) { drawn.post($0) }
    _ = materializer.ingest(events, context: read.context, muted: read.muted.ids)
    let posts = read.notes.keys.compactMap(materializer.post)
    let named = posts.flatMap { $0.mentions + ($0.quotedPost?.mentions ?? []) }
    people = Set(read.notes.values.map(\.pubkey) + read.context.map(\.pubkey) + read.named + named)
    arrange()
    windowChanged()
  }

  /// A batch the store inserted changes this conversation: a reply or a deletion naming a note of it, a note it waits
  /// for, or a profile of an author in it. Anything does before the first read, which the batch may be newer than.
  public func touches(_ batch: [Event]) -> Bool {
    guard let read else { return !batch.isEmpty }
    return batch.contains { event in
      if read.thread.wanted[event.id] != nil || materializer.waitsForCard(event.id) { return true }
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
    for id in result.failed where lookups[id] != .deleted { lookups[id] = .failed }
    for id in result.notFound where lookups[id] != .deleted { lookups[id] = .notFound }
    arrange()
  }
}
