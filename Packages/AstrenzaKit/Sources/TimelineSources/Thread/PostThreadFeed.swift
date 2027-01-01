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
  /// The post asked for, by the name its relays are asked for it: an article's address, also when it was named by an id.
  public let opened: PostName
  /// The newest version of each article among them, which shows in the place of the one the conversation names.
  let articles: [EventID: Event]
  /// The deletions naming them, their authors' profiles and the notes their cards show.
  public let context: [Event]
  /// The muted ones among both.
  public let muted: HomeMuteVerdict
  /// Every note read, also those with no place yet, and the start: a new note that names one may belong here.
  let known: Set<EventID>
  let authors: Set<PublicKey>

  /// The version an opened article shows.
  var article: Event? { articles[thread.opened.id] }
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
  /// The opened article: the first version this page showed, whose id the answers to it and its place on the page go by,
  /// and the newest, which shows. So an article that is changed while somebody looks at it changes its words only.
  private var article: OpenedArticle?
  /// The versions of articles that were read or that a relay sent (`learn`). The store keeps the newest alone, and only
  /// these say which article the id of another one names.
  private var versions: [EventID: Event] = [:]

  /// Stands in the conversation for an opened article of which no version is stored.
  public static let unread: EventID = {
    let hex = String(repeating: "0", count: 63) + "2"
    guard let id = EventID(hex: hex) else { preconditionFailure("the place of an article") }
    return id
  }()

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

  /// The conversation around `name`; around the post it reposts when it is a repost. It lists `limit` replies. `anew`: the
  /// user asked for it, so what ended since the last read goes, but for the post itself.
  public func read(
    _ name: PostName, mutes: MuteRules = .none, limit: Int = replyLimit, anew: Bool = false
  ) throws -> PostThreadRead {
    dispatchPrecondition(condition: .notOnQueue(.main))
    kept = anew ? [] : try HomeStoreReads.held(kept.map(\.id), in: store)
    let (openedName, opened) = try opened(by: name)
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
    let articles = try newest(among: notes)
    let thread = PostThread(opened: opened, notes: notes, deleted: try deleted(among: notes, articles), limit: limit)

    let listed = (thread.parents + [thread.opened] + thread.replies).compactMap { notes[$0.id] }
    let rows = Set(listed.map(\.id))
    // The notes its cards show, as those that ended meanwhile are found by no read, and the versions that show.
    let cards = (kept + articles.values).filter { !rows.contains($0.id) }
    let found = try HomeStoreReads.context(
      for: (listed + cards).sorted(by: Event.listedBefore), opened: opened, in: store
    ) { _ in false }
    let context = found + cards.filter { card in !found.contains { $0.id == card.id } }
    kept = (listed + context).filter { $0.endsAt != nil }
    return PostThreadRead(
      number: nextRead(), thread: thread, notes: Dictionary(uniqueKeysWithValues: listed.map { ($0.id, $0) }),
      opened: openedName, articles: articles, context: context, muted: mutes.verdict(on: listed + context),
      known: Set(notes.events.keys).union([opened, start].compactMap(\.self)),
      authors: Set(notes.events.values.map(\.pubkey)))
  }

  /// The post a detail of `name` is of: the one it reposts, when it is a repost, and the article an id is a version of.
  /// With the id its place in the conversation goes by.
  func opened(by name: PostName) throws -> (name: PostName, id: EventID) {
    var name = name
    // A repost, then what it reposts.
    for _ in 0..<2 {
      guard case .id(let id) = name else { break }
      let event = try store.event(id: id) ?? versions[id]
      if let event { learn([event]) }
      let next = event.flatMap(HomePost.init(event:))?.repostTarget ?? event?.articleAddress.map(PostName.address)
      guard let next else { return (name, id) }
      name = next
    }
    guard case .address(let address) = name else { return (name, name.id ?? Self.unread) }
    if let newest = try store.post(named: name) {
      let first = article?.address == address ? article?.first : nil
      article = OpenedArticle(address: address, first: first ?? newest, newest: newest)
    }
    return (name, article?.address == address ? article?.first.id ?? Self.unread : Self.unread)
  }

  /// Remembers the versions of articles among `events`: a relay may send one that the store holds a newer one of.
  public func learn(_ events: [Event]) {
    for event in events where event.articleAddress != nil { versions[event.id] = event }
  }

  /// The version of an article that `id` names, when the store holds another one of it. It keeps its place for what
  /// answers it, and the other one shows there.
  private func replaced(_ id: EventID) throws -> Event? {
    guard let version = versions[id], try store.post(named: version.lastingName) != nil else { return nil }
    return version
  }

  /// The newest version of each article among `notes`, by the id of the one that has its place.
  private func newest(among notes: ConversationNotes) throws -> [EventID: Event] {
    var newest: [EventID: Event] = [:]
    for event in notes.events.values {
      guard let address = event.articleAddress else { continue }
      learn([event])
      newest[event.id] =
        try address == article?.address ? article?.newest : store.post(named: .address(address)) ?? event
    }
    return newest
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

  /// NIP-09: only its author takes a note back, and an article by its address or by the id of the version shown.
  private func deleted(among notes: ConversationNotes, _ articles: [EventID: Event]) throws -> Set<EventID> {
    let deletions = try store.deletions(
      of: Set(notes.events.keys).union(articles.values.map(\.id)),
      and: Set(articles.values.compactMap(\.articleAddress)))
    var deleted = Set(articles.filter { article in deletions.contains { $0.deletes(article.value) } }.keys)
    for deletion in deletions {
      for case let id? in deletion.tags.lazy.filter({ $0.name == "e" }).map({ $0.value.flatMap(EventID.init(hex:)) })
      where notes[id]?.pubkey == deletion.pubkey && articles[id] == nil { deleted.insert(id) }
    }
    return deleted
  }

  /// The post, also when it ended while somebody looked at it, and what it answers, up to the start; a note's root too,
  /// in case one between is not stored.
  private func readParents(of opened: EventID, into notes: inout ConversationNotes) throws {
    var waiting = [opened]
    while let id = waiting.popLast(), notes.events.count <= Self.parentLimit {
      let version = id == article?.first.id ? article?.first : nil
      let event =
        try version ?? (id == opened ? store.event(id: id) : events(matching: Filter(ids: [id], limit: 1)).first)
        ?? replaced(id)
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

/// The versions of an article its page goes by.
private struct OpenedArticle {
  let address: EventCoordinate
  let first: Event
  let newest: Event
}
