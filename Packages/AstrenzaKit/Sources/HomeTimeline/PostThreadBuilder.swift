import NostrKit

/// Finds the places of a conversation (`PostThread`).
struct PostThreadBuilder {
  private let opened: EventID
  private let notes: ConversationNotes
  private let deleted: Set<EventID>
  private(set) var wanted: [EventID: NoteHints] = [:]
  private(set) var wantedInOrder: [EventID] = []
  /// The notes that have a place already: each is shown once, whatever the tags say (a cycle included).
  private var placed: Set<EventID>
  /// Where the chain above a note ends, for those looked at.
  private var ends: [EventID: End] = [:]

  init(opened: EventID, notes: ConversationNotes, deleted: Set<EventID>) {
    self.opened = opened
    self.notes = notes
    self.deleted = deleted
    placed = [opened]
    if notes[opened] == nil { want(opened, NoteHints()) }
  }

  func entry(_ id: EventID, depth: Int = 0) -> PostThread.Entry {
    var entry = PostThread.Entry(id: id, depth: depth)
    entry.answers = notes.answered(by: id)
    guard let note = notes[id] else {
      entry.missing = .loading
      return entry
    }
    if deleted.contains(id) {
      entry.missing = .deleted
    } else if !note.isDrawnAsPost {
      entry.missing = .unsupported(kind: note.kind)
    }
    return entry
  }

  private mutating func want(_ id: EventID, _ hints: NoteHints) {
    if wanted[id] == nil { wantedInOrder.append(id) }
    wanted[id] = wanted[id].map { $0.merged(with: hints) } ?? hints
  }

  /// A note not stored is wanted, with what `id`, which names it, says of where it is.
  private mutating func want(_ reference: EventReference, author: PublicKey?, namedBy id: EventID) {
    guard notes[reference.id] == nil else { return }
    want(
      reference.id,
      NoteHints(explicit: reference.relay.map { [$0] } ?? [], author: reference.author ?? author, referencing: [id]))
  }

  private mutating func wantParent(of id: EventID) {
    guard let place = notes.places[id] else { return }
    want(place.parent, author: notes.author(namedFor: place, by: id), namedBy: id)
  }

  // MARK: Parents

  /// Up from the opened post. Where the chain breaks at a note not stored, the start of the conversation, which a reply
  /// names too, still goes on top when it is stored.
  mutating func takeParents() -> [PostThread.Entry] {
    var above: [PostThread.Entry] = []
    var below: EventID? = opened
    while let id = below, let place = notes.places[id] {
      wantParent(of: id)
      if let root = place.root { want(root, author: nil, namedBy: id) }
      guard placed.insert(place.parent.id).inserted else { break }
      above.append(entry(place.parent.id))
      below = place.parent.id
      if notes[place.parent.id] == nil, let root = place.root?.id, notes[root] != nil, placed.insert(root).inserted {
        above.append(entry(root))
        below = root
      }
    }
    return above.reversed()
  }

  // MARK: Replies

  /// Where the notes above a reply lead.
  private enum End {
    /// To the opened post.
    case here
    /// To a note that is not stored.
    case missing(EventID)
    /// To a note that is not in this conversation, or round in a circle. With the reply that says it is in this one all
    /// the same, by naming the opened post as the start, when there is one: the uppermost.
    case elsewhere(EventID?)
  }

  /// The replies to the opened post, each followed by the replies to it. A note that names the opened post as the start
  /// shows in any case: under the empty place of its parent when that is not stored, as a reply to the opened post when
  /// its tags lead elsewhere. One that names only the start both have shows under its missing parent when it names the
  /// opened post between the two. Otherwise nothing says which branch it is in, and its parent is only looked for.
  mutating func takeReplies(start: EventID) -> [PostThread.Entry] {
    let children = self.children
    // Of each missing note: the oldest reply to it, by which it is placed, and whether its place is here.
    var gaps: [EventID: Bool] = [:]
    var tops = Set(children[opened] ?? [])
    for (id, place) in notes.places where !placed.contains(id) {
      let namesOpened = place.root?.id == opened
      guard namesOpened || place.root?.id == start else { continue }
      switch end(above: id) {
      case .here: break
      case .missing(let gap): gaps[gap] = gaps[gap] == true || namesOpened || place.between.contains(opened)
      case .elsewhere(let top): if namesOpened, let top { tops.insert(top) }
      }
    }
    var order = tops.map { (id: $0, at: $0) }
    for (gap, isHere) in gaps where isHere { order += (children[gap]?.first).map { [(gap, $0)] } ?? [] }
    order.sort { isOlder($0.at, $1.at) }

    var replies: [PostThread.Entry] = []
    for (id, _) in order { place(id, children, into: &replies) }
    let elsewhere = gaps.filter { !$0.value }.compactMap { gap in children[gap.key]?.first.map { (gap.key, $0) } }
    for (gap, _) in elsewhere.sorted(by: { isOlder($0.1, $1.1) }) {
      for id in children[gap] ?? [] { wantParent(of: id) }
    }
    return Self.withoutEmptyDeletions(replies)
  }

  /// The notes without a place yet, by the note they answer, oldest first.
  private var children: [EventID: [EventID]] {
    var children: [EventID: [EventID]] = [:]
    for (id, place) in notes.places where !placed.contains(id) { children[place.parent.id, default: []].append(id) }
    return children.mapValues { $0.sorted(by: isOlder) }
  }

  /// Up from `id`, which has no place yet. What is found holds for every note passed.
  private mutating func end(above id: EventID) -> End {
    var path: [EventID] = []
    var passed: [EventID: Int] = [:]
    var next = id
    var found: End?
    while found == nil {
      if let known = ends[next] {
        found = known
      } else if let first = passed[next] {
        found = .elsewhere(path[first...].filter { notes.places[$0]?.root?.id == opened }.min(by: isOlder))
      } else if next == opened {
        found = .here
      } else if notes[next] == nil {
        found = .missing(next)
      } else if let place = notes.places[next], !placed.contains(next) {
        passed[next] = path.count
        path.append(next)
        next = place.parent.id
      } else {
        found = .elsewhere(nil)
      }
    }
    var end = found ?? .elsewhere(nil)
    for id in path.reversed() {
      if case .elsewhere(nil) = end, notes.places[id]?.root?.id == opened { end = .elsewhere(id) }
      ends[id] = end
    }
    return end
  }

  /// `id` and everything under it, unless it has a place already. No recursion: a chain can be hundreds of notes long.
  private mutating func place(
    _ id: EventID, _ children: [EventID: [EventID]], into replies: inout [PostThread.Entry]
  ) {
    var waiting = [(id: id, depth: 0)]
    while let next = waiting.popLast() {
      guard placed.insert(next.id).inserted else { continue }
      replies.append(entry(next.id, depth: next.depth))
      let answers = children[next.id] ?? []
      if notes[next.id] == nil { for answer in answers { wantParent(of: answer) } }
      waiting += answers.reversed().map { ($0, next.depth + 1) }
    }
  }

  /// A deleted reply keeps its place only for the replies under it.
  private static func withoutEmptyDeletions(_ replies: [PostThread.Entry]) -> [PostThread.Entry] {
    var kept: [PostThread.Entry] = []
    for reply in replies.reversed() {
      if reply.missing == .deleted, (kept.last?.depth ?? 0) <= reply.depth { continue }
      kept.append(reply)
    }
    return kept.reversed()
  }

  private func isOlder(_ lhs: EventID, _ rhs: EventID) -> Bool {
    guard let left = notes[lhs]?.createdAt, let right = notes[rhs]?.createdAt, left != right else { return lhs < rhs }
    return left < right
  }

  // MARK: Lines

  /// The replies as they are drawn: indented no further than the cap, with the lines between them, and with whom each
  /// answers where the row above it is not that note. From the last to the first: a line goes on where a later one
  /// needs it.
  static func joined(_ replies: [PostThread.Entry], under opened: EventID) -> [PostThread.Entry] {
    let cap = PostThread.depthCap
    var joined = replies
    var needed = Array(repeating: false, count: cap)
    for index in replies.indices.reversed() {
      let depth = replies[index].depth
      let answersRowAbove = depth > 0 && index > 0 && replies[index - 1].depth == depth - 1
      let next = index + 1 < replies.count ? replies[index + 1].depth : 0
      joined[index].depth = min(depth, cap)
      joined[index].endsBranch = next == 0
      if depth == 0 {
        joined[index].saysWhom = replies[index].answers.map { $0.id != opened } ?? false
      } else {
        joined[index].saysWhom = !answersRowAbove
      }
      var lines = PostThread.Lines()
      if depth < cap {
        lines.hangs = needed[depth]
        needed[depth] = false
      } else {
        lines.hangs = next == depth + 1
      }
      if (1...cap).contains(depth) {
        lines.top = .branch(continues: needed[depth - 1])
        needed[depth - 1] = true
      } else if depth > cap, answersRowAbove {
        lines.top = .straight
      }
      lines.passing = (0..<min(depth, cap)).filter { needed[$0] && !(depth <= cap && $0 == depth - 1) }
      joined[index].lines = lines
    }
    return joined
  }
}
