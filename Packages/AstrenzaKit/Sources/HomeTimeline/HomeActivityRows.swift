import NostrKit

/// How what people did with one post stands in Mentions, as the user chooses it.
public enum HomeActivityGrouping: String, Codable, CaseIterable, Sendable {
  /// A row for each.
  case each
  /// The reactions to one post, and the reposts of one post, that stand next to each other in the list: anything between
  /// them ends a row, so the order in which things happened stays readable.
  case adjacent
  /// One row for each post, wherever in the list its reactions and reposts would stand.
  case byPost
}

/// Which entries of Mentions stand together in one row (docs/spec.md, "Mentions", `HomeActivityGrouping`).
///
/// A list made anew has the rows its order alone makes. After that no row is split and no two are put together, or what
/// is being read would move: an entry that lands between two of a row goes in right below that row, and one that lands
/// next to a row of its kind joins it. A row stands where its newest entry stands, and stays there when that one goes.
/// So its place only ever moves up, and never past another row: the shown rows stay sorted by it. By post that means that
/// a newer one, once something stands above the row of its post, begins another row, until the list opens anew
/// (`gather()`); an older one goes into the row that is there.
struct HomeActivityRows: Sendable {
  let grouping: HomeActivityGrouping

  init(grouping: HomeActivityGrouping = .adjacent) { self.grouping = grouping }

  /// What the entries of a row have in common.
  struct Subject: Hashable, Sendable {
    let post: EventID
    let isRepost: Bool
  }

  struct Entry: Sendable {
    let order: HomeOrder
    let person: PublicKey
    /// What a reaction is drawn as, the same for two that look the same.
    var sign: String?
    /// `nil`: a row of its own, whatever stands beside it.
    var subject: Subject?
  }

  /// The rows by name. A row without entries stands until its list took it away (`drop(_:)`).
  private(set) var rows: [EventID: Row] = [:]
  private var homes: [EventID: (row: EventID, order: HomeOrder)] = [:]
  /// Every entry and every row's place, each newest first, with the row it belongs to.
  private var entries: [Stop] = []
  private(set) var places: [Stop] = []
  /// By post: the rows of each.
  private var ofPost: [Subject: [EventID]] = [:]

  struct Stop: Sendable {
    let order: HomeOrder
    let row: EventID
  }

  /// What `add(_:)` did: the rows it made, by their newest entry, and the entries that joined a row.
  struct Added {
    var made: [EventID: EventID] = [:]
    var joined: [(entry: EventID, row: EventID)] = []
  }

  func row(of entry: EventID) -> EventID? { homes[entry]?.row }

  /// The place of the first row.
  var newestPlace: HomeOrder? { places.first?.order }

  // MARK: Entries

  /// Takes the entries of one batch, together: what stands between two of them decides, not which is looked at first.
  mutating func add(_ new: [Entry]) -> Added {
    var added = Added()
    for run in runs(new.map(grouped).sorted { $0.order < $1.order }) { settle(run, &added) }
    return added
  }

  /// What a repost is in a row that reactions stand in too.
  private static let repost = "repost"

  private func grouped(_ entry: Entry) -> Entry {
    var entry = entry
    switch grouping {
    case .each: entry.subject = nil
    case .adjacent: break
    case .byPost:
      guard let subject = entry.subject, subject.isRepost else { break }
      entry.subject = Subject(post: subject.post, isRepost: false)
      entry.sign = Self.repost
    }
    return entry
  }

  /// `new`, cut where an entry or a row stands between two of them.
  private func runs(_ new: [Entry]) -> [[Entry]] {
    var runs: [[Entry]] = []
    var last: (Int, Int)?
    for entry in new {
      let gap = (entries.index(for: entry.order, by: \.order), places.index(for: entry.order, by: \.order))
      if let last, last == gap { runs[runs.count - 1].append(entry) } else { runs.append([entry]) }
      last = gap
    }
    return runs
  }

  /// One run: its first entries join what stands above it, its last ones what stands below it, and the others are rows
  /// of their own. Beside it stand the next entry, and the next row as the list shows it, which can be another one: a
  /// late row stands below the whole row it landed in.
  private mutating func settle(_ run: [Entry], _ added: inout Added) {
    guard let newest = run.first?.order else { return }
    let entry = entries.index(for: newest, by: \.order)
    let place = places.index(for: newest, by: \.order)
    var above = [EventID]()
    if entry > 0 { above.append(entries[entry - 1].row) }
    if place > 0 { above.append(places[place - 1].row) }
    // The row of the entry below takes the run only when it stands above it: another row could stand between them, and a
    // row never moves up past one.
    var below = [EventID]()
    if entry < entries.count, let row = rows[entries[entry].row], row.place < newest { below.append(row.name) }
    if place < places.count { below.append(places[place].row) }

    var parts = Self.parts(run)
    if let part = parts.first, let row = standing(above: part) ?? match(part, in: above) {
      join(part, row, &added)
      parts.removeFirst()
    }
    if let part = parts.last, let row = standing(above: part) ?? match(part, in: below) {
      join(part, row, &added)
      parts.removeLast()
    }
    for part in parts {
      if let row = standing(above: part) { join(part, row, &added) } else { make(part, &added) }
    }
  }

  /// By post: the newest row of the post, when it stands above `part`.
  private func standing(above part: [Entry]) -> EventID? {
    guard let subject = part.first?.subject, let row = ofPost[subject]?.compactMap({ rows[$0] }).min(by: Row.isAbove),
      let newest = part.first?.order, row.place < newest
    else { return nil }
    return row.name
  }

  /// A list that opens anew, by post: of each post's rows the newest takes in everybody of the others. Returns those
  /// that are empty now, which stand until the list took them away, and those that took somebody in.
  mutating func gather() -> (emptied: [EventID], grown: [EventID]) {
    var (emptied, grown): ([EventID], [EventID]) = ([], [])
    for names in ofPost.values where names.count > 1 {
      let several = names.compactMap { rows[$0] }.sorted(by: Row.isAbove)
      guard let newest = several.first else { continue }
      for row in several.dropFirst() {
        for entry in row.entries {
          _ = remove(entry.order.id)
          take(entry, newest.name)
        }
        emptied.append(row.name)
      }
      grown.append(newest.name)
    }
    return (emptied, grown)
  }

  /// `run`, cut where the subject changes.
  private static func parts(_ run: [Entry]) -> [[Entry]] {
    var parts: [[Entry]] = []
    for entry in run {
      if let subject = entry.subject, parts.last?.first?.subject == subject {
        parts[parts.count - 1].append(entry)
      } else {
        parts.append([entry])
      }
    }
    return parts
  }

  private func match(_ part: [Entry], in names: [EventID]) -> EventID? {
    guard let subject = part.first?.subject else { return nil }
    return names.first { rows[$0]?.subject == subject }
  }

  private mutating func join(_ part: [Entry], _ name: EventID, _ added: inout Added) {
    for entry in part {
      take(entry, name)
      added.joined.append((entry.order.id, name))
    }
    guard let newest = part.first?.order, let place = rows[name]?.place, newest < place else { return }
    places.remove(at: places.index(for: place, by: \.order))
    places.insert(Stop(order: newest, row: name), at: places.index(for: newest, by: \.order))
    rows[name]?.place = newest
  }

  private mutating func make(_ part: [Entry], _ added: inout Added) {
    guard let newest = part.first else { return }
    let name = freeName(newest.order.id)
    rows[name] = Row(name: name, subject: newest.subject, place: newest.order)
    if grouping == .byPost, let subject = newest.subject { ofPost[subject, default: []].append(name) }
    places.insert(Stop(order: newest.order, row: name), at: places.index(for: newest.order, by: \.order))
    for entry in part { take(entry, name) }
    added.made[newest.order.id] = name
  }

  private mutating func take(_ entry: Entry, _ name: EventID) {
    entries.insert(Stop(order: entry.order, row: name), at: entries.index(for: entry.order, by: \.order))
    homes[entry.order.id] = (name, entry.order)
    rows[name]?.add(entry)
  }

  /// A row is named after its newest entry when it is made. That one can go (a mute) and come back while its row stands,
  /// and be a row of its own then.
  private func freeName(_ id: EventID) -> EventID {
    var (name, bytes) = (id, id.bytes)
    while rows[name] != nil {
      bytes[31] &+= 1
      name = EventID(bytes: bytes) ?? name
    }
    return name
  }

  /// The entry goes, and the row it was in is another; `nil` when it was in none.
  mutating func remove(_ entry: EventID) -> EventID? {
    guard let home = homes.removeValue(forKey: entry) else { return nil }
    entries.remove(at: entries.index(for: home.order, by: \.order))
    rows[home.row]?.remove(home.order)
    return home.row
  }

  /// The list took the row away, which has no entry any more.
  mutating func drop(_ name: EventID) {
    guard let row = rows[name], row.entries.isEmpty else { return }
    rows[name] = nil
    places.remove(at: places.index(for: row.place, by: \.order))
    guard let subject = row.subject, let others = ofPost[subject]?.filter({ $0 != name }) else { return }
    ofPost[subject] = others.isEmpty ? nil : others
  }

  /// Those of the row who are muted now, until a pull takes them away: it draws the others only.
  mutating func silence(_ silent: Set<EventID>, in name: EventID) { rows[name]?.silence(silent) }
}

extension HomeActivityRows {
  struct Row: Sendable {
    let name: EventID
    let subject: Subject?
    /// Where the row stands: its newest entry's place, also after that one went.
    fileprivate(set) var place: HomeOrder
    /// Newest first.
    private(set) var entries: [Entry] = []
    private var silent: Set<EventID> = []
    /// The people the row draws and what they reacted with, each at the newest entry it has.
    private(set) var people = NewestOfEach<PublicKey>()
    private(set) var signs = NewestOfEach<String>()
    /// The entries it ever took.
    private(set) var arrived = 0

    fileprivate init(name: EventID, subject: Subject?, place: HomeOrder) {
      (self.name, self.subject, self.place) = (name, subject, place)
    }

    static func isAbove(_ lhs: Row, _ rhs: Row) -> Bool { lhs.place < rhs.place }

    /// Everybody in it is muted: it draws them all, dimmed.
    private var isSilent: Bool { !silent.isEmpty && silent.count == entries.count }

    fileprivate mutating func add(_ entry: Entry) {
      let wasSilent = isSilent
      entries.insert(entry, at: entries.index(for: entry.order, by: \.order))
      arrived += 1
      if wasSilent { drawAgain() } else { draw(entry) }
    }

    fileprivate mutating func remove(_ order: HomeOrder) {
      let wasSilent = isSilent
      let entry = entries.remove(at: entries.index(for: order, by: \.order))
      if silent.remove(order.id) == nil || wasSilent {
        people.remove(entry.person, at: order)
        if let sign = entry.sign { signs.remove(sign, at: order) }
        if !wasSilent, isSilent { drawAgain() }
      }
    }

    fileprivate mutating func silence(_ silent: Set<EventID>) {
      guard silent != self.silent else { return }
      self.silent = silent
      drawAgain()
    }

    private mutating func drawAgain() {
      (people, signs) = (NewestOfEach(), NewestOfEach())
      let drawn = entries.filter { !silent.contains($0.order.id) }
      for entry in drawn.isEmpty ? entries : drawn { draw(entry) }
    }

    private mutating func draw(_ entry: Entry) {
      people.add(entry.person, at: entry.order)
      if let sign = entry.sign { signs.add(sign, at: entry.order) }
    }
  }
}

/// Keys that come up at many places, each listed once, at the newest: whom a row names, without a walk over all who are
/// in it whenever one more comes.
struct NewestOfEach<Key: Hashable & Sendable>: Sendable {
  private var all: [Key: [HomeOrder]] = [:]
  /// The newest place of each, the newest first.
  private(set) var places: [HomeOrder] = []

  var count: Int { places.count }

  mutating func add(_ key: Key, at order: HomeOrder) {
    change(key) { $0.insert(order, at: $0.index(for: order, by: \.self)) }
  }

  mutating func remove(_ key: Key, at order: HomeOrder) {
    change(key) { $0.remove(at: $0.index(for: order, by: \.self)) }
  }

  private mutating func change(_ key: Key, _ change: (inout [HomeOrder]) -> Void) {
    var known = all.removeValue(forKey: key) ?? []
    let before = known.first
    change(&known)
    if !known.isEmpty { all[key] = known }
    guard known.first != before else { return }
    if let before { places.remove(at: places.index(for: before, by: \.self)) }
    if let newest = known.first { places.insert(newest, at: places.index(for: newest, by: \.self)) }
  }
}

extension Array {
  /// Where `order` is, or goes, in a list sorted by `key` (binary search).
  fileprivate func index(for order: HomeOrder, by key: (Element) -> HomeOrder) -> Int {
    var (low, high) = (0, count)
    while low < high {
      let middle = (low + high) / 2
      if key(self[middle]) < order { low = middle + 1 } else { high = middle }
    }
    return low
  }
}
