import Dispatch
import HomeTimeline
import NostrKit
import RelayCore
import StoreCore

/// What the store holds of a conversation: its order, its notes, and what showing them needs beside them
/// (`HomeStoreReads`).
public struct PostThreadRead: Sendable {
  /// Counts the feed's reads, so an older one never replaces a newer one.
  public let number: Int
  /// The conversation around the post the detail is of: the post asked for, or the one it reposts.
  public let thread: PostThread
  /// The stored events it lists, by id: the opened post, its parents and its replies.
  public let notes: [EventID: Event]
  /// The deletions naming them, their authors' profiles and the notes their cards show.
  public let context: [Event]
  /// The muted ones among both.
  public let muted: HomeMuteVerdict
  /// Every note read, also those with no place yet, and the start: a new note that names one may belong here.
  let known: Set<EventID>
  let authors: Set<PublicKey>
}

/// A post detail's store reads, off the main actor like Home's (`HomeFeed`). Every read reads the whole conversation:
/// it is small, and a second copy kept in step with the store batch by batch would have to know every rule by which a
/// late note connects two others.
public actor PostThreadFeed {
  let store: any EventStore & Sendable
  private var reads = 0
  /// What was read last and has an end (NIP-40). Once that has passed the store lists it no more, but a page that is
  /// open shows it until the conversation is read `anew`: nothing under the reader goes by itself.
  private var kept: [Event] = []

  /// Posts read upwards, at most. Above them the conversation starts at the oldest one read.
  static let parentLimit = 200
  /// Replies listed at first, and how many more each time the user asks for more.
  public static let replyLimit = 1_000
  /// Notes read for each reply listed, at most: the store gives the newest first, and the list begins with the oldest.
  static let readsPerReply = 5
  /// Notes read in all, at most: a store's question can name no more of them.
  static let readLimit = 30_000

  public init(store: any EventStore & Sendable) {
    self.store = store
  }

  /// The conversation around `id`; around the post it reposts when it is a repost. It lists `limit` replies. `anew`: the
  /// user asked for it, so what ended since the last read goes, but for the post itself.
  public func read(
    _ id: EventID, mutes: MuteRules = .none, limit: Int = replyLimit, anew: Bool = false
  ) throws -> PostThreadRead {
    dispatchPrecondition(condition: .notOnQueue(.main))
    kept = anew ? [] : try HomeStoreReads.held(kept.map(\.id), in: store)
    let opened = try opened(by: id)
    var notes = ConversationNotes()
    try readParents(of: opened, into: &notes)
    let start = PostThread(opened: opened, notes: notes).start
    let most = min(limit * Self.readsPerReply, Self.readLimit)
    try readReplies(to: [opened], opened: opened, most: most, into: &notes)
    if let start { try readBranches(from: start, opened: opened, most: most, into: &notes) }
    // A note can name nothing but the missing post it answers, which has a place here for another answer to it.
    if notes.places.values.contains(where: { notes[$0.parent.id] == nil }) {
      let gaps = PostThread(opened: opened, notes: notes, limit: limit).replies.filter { $0.missing == .loading }
      try readReplies(to: gaps.map(\.id), opened: opened, most: most, into: &notes)
    }
    let thread = PostThread(opened: opened, notes: notes, deleted: try deleted(among: notes), limit: limit)

    let listed = (thread.parents + [thread.opened] + thread.replies).compactMap { notes[$0.id] }
    let rows = Set(listed.map(\.id))
    // The notes its cards show: those that ended meanwhile are found by no read.
    let cards = kept.filter { !rows.contains($0.id) }
    let found = try HomeStoreReads.context(for: (listed + cards).sorted(by: Event.listedBefore), in: store) { _ in
      false
    }
    let context = found + cards.filter { card in !found.contains { $0.id == card.id } }
    kept = (listed + context).filter { $0.endsAt != nil }
    return PostThreadRead(
      number: nextRead(), thread: thread, notes: Dictionary(uniqueKeysWithValues: listed.map { ($0.id, $0) }),
      context: context, muted: mutes.verdict(on: listed + context),
      known: Set(notes.events.keys).union([opened, start].compactMap(\.self)),
      authors: Set(notes.events.values.map(\.pubkey)))
  }

  /// The post a detail of `id` is of: the one it reposts, when it is a repost.
  func opened(by id: EventID) throws -> EventID {
    try store.event(id: id).flatMap(HomePost.init(event:))?.repostTarget ?? id
  }

  /// The stored events, and what is kept of those that ended.
  private func events(matching filter: Filter) throws -> [Event] {
    try store.events(matching: filter) + kept.filter(filter.matches)
  }

  func nextRead() -> Int {
    reads += 1
    return reads
  }

  /// The stored relay lists of `authors` (kind 10002 and the older one in kind 3): the relays they read replies from.
  public func relayLists(of authors: [PublicKey]) throws -> [Event] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    guard !authors.isEmpty else { return [] }
    return try store.events(
      matching: Filter(authors: authors, kinds: [RelayLists.relayListKind, RelayLists.contactListKind]))
  }

  /// The relays that sent these notes, each once.
  public func relays(seen ids: [EventID]) throws -> [RelayURL] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return try Set(ids.flatMap { try store.relays(seen: $0) }).sorted()
  }

  /// NIP-09: only its author takes a note back.
  private func deleted(among notes: ConversationNotes) throws -> Set<EventID> {
    let deletions = try store.events(matching: Filter(kinds: [5], tagValues: ["e": notes.events.keys.map(\.hex)]))
    var deleted: Set<EventID> = []
    for deletion in deletions {
      for case let id? in deletion.tags.lazy.filter({ $0.name == "e" }).map({ $0.value.flatMap(EventID.init(hex:)) })
      where notes[id]?.pubkey == deletion.pubkey { deleted.insert(id) }
    }
    return deleted
  }

  /// The post, also when it ended while somebody looked at it, and what it answers, up to the start; a note's root too,
  /// in case one between is not stored.
  private func readParents(of opened: EventID, into notes: inout ConversationNotes) throws {
    var waiting = [opened]
    while let id = waiting.popLast(), notes.events.count <= Self.parentLimit {
      let event = try id == opened ? store.event(id: id) : events(matching: Filter(ids: [id], limit: 1)).first
      guard notes[id] == nil, let event else { continue }
      notes.insert(event)
      guard let place = notes.places[id] else { continue }
      waiting += [place.root?.id, place.parent.id].compactMap(\.self)
    }
  }

  /// The replies to `ids`, then the replies to them, and so on: a reply to a reply names the start of the conversation
  /// and the note it answers, which is not the opened post when that one is a reply itself. A stored note they answer
  /// that is no reply here (it only quotes the opened post) is read too: its place would else say it is loading for
  /// ever.
  private func readReplies(
    to ids: [EventID], opened: EventID, most: Int, into notes: inout ConversationNotes
  ) throws {
    var read = Set(ids)
    var asked = ids
    while !asked.isEmpty, read.count <= most {
      let naming = try events(matching: Filter(kinds: [1], tagValues: ["e": asked.map(\.hex)], limit: most))
      var found: [EventID] = []
      for event in naming where notes[event.id] == nil {
        guard let answered = event.replyReferences,
          read.contains(answered.parent.id) || answered.root?.id == opened
        else { continue }
        notes.insert(event)
        found.append(event.id)
      }
      read.formUnion(found)
      asked = found
    }
    try readParents(ofReplies: Array(read), into: &notes)
  }

  /// The stored notes these answer, and those they answer in turn.
  private func readParents(ofReplies ids: [EventID], into notes: inout ConversationNotes) throws {
    var sought: Set<EventID> = []
    var below = ids
    while !below.isEmpty {
      let above = Set(below.compactMap { notes.places[$0]?.parent.id })
        .filter { notes[$0] == nil && sought.insert($0).inserted }
      guard !above.isEmpty else { return }
      let found = try events(matching: Filter(ids: above.sorted()))
      for event in found { notes.insert(event) }
      below = found.map(\.id)
    }
  }

  /// The notes of the conversation that `start` began whose chain breaks at a note that is not stored: it may answer the
  /// opened post, or a reply to it. The other branches are left out.
  private func readBranches(
    from start: EventID, opened: EventID, most: Int, into notes: inout ConversationNotes
  ) throws {
    let naming = try events(matching: Filter(kinds: [1], tagValues: ["e": [start.hex]], limit: most))
    var all = notes
    let others = naming.filter { notes[$0.id] == nil && $0.replyReferences?.root?.id == start }
    for event in others { all.insert(event) }
    try readParents(ofReplies: others.map(\.id), into: &all)
    // Whether the chain above a note breaks, for every note passed on the way up.
    var breaks: [EventID: Bool] = [opened: false, start: false]
    for event in others {
      var path: [EventID] = []
      var next = event.id
      while breaks[next] == nil, notes[next] == nil, all[next] != nil, let parent = all.places[next]?.parent.id {
        breaks[next] = false
        path.append(next)
        next = parent
      }
      let isBroken = breaks[next] ?? (all[next] == nil)
      for id in path { breaks[id] = isBroken }
    }
    let loose = all.events.keys.filter { notes[$0] == nil && breaks[$0] == true }
    for id in loose { if let event = all[id] { notes.insert(event) } }
    try readReplies(to: loose.sorted(), opened: opened, most: most, into: &notes)
  }
}
