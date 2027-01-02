import NostrKit
import ZapCore

/// Everybody who stands in one row of Mentions (`HomeActivityRows`), as the row draws them.
public struct HomeActivityCrowd: Hashable, Sendable {
  /// Where the row stands: at its newest entry.
  let place: HomeOrder
  /// The people, each once by the newest thing they did, the newest first: as many as a row has room for. Without the
  /// card, which is the row's.
  public let people: [HomePost]
  /// How many people there are.
  public let count: Int
  /// The different things they reacted with, each by its newest reaction, the newest first.
  public let signs: [HomePost]
  /// The row has the form for several people, with a line of its own for what they did. A shown row can still have the
  /// form it had before somebody joined it or went (`HomePost.inForm(of:)`).
  public fileprivate(set) var isSeveral: Bool
  /// How many entries the row ever took: one more is news, though no row came.
  public let arrived: Int

  /// The people and the emoji a row can draw, at most: more than fit on the widest iPhone.
  static let shownPeople = 10
  static let shownSigns = 8
}

extension HomePost {
  /// Who did what the row says, the newest first; the row's own person where it is one of its own.
  public var people: [HomePost] { crowd?.people ?? [self] }
  /// One reaction for each emoji the row draws.
  public var signs: [HomePost] { crowd?.signs ?? [self] }

  /// The same with the lines that `shown`, the row as it stands on the screen, has for the people in it.
  public func inForm(of shown: HomePost) -> HomePost {
    guard let form = shown.crowd?.isSeveral else { return self }
    var post = self
    post.crowd?.isSeveral = form
    return post
  }

  /// What the row says of its place among others: not for a zap, a reply, a mention or a quote.
  fileprivate var activityEntry: HomeActivityRows.Entry {
    var entry = HomeActivityRows.Entry(order: order, person: author)
    guard let post = card?.name.id else { return entry }
    switch activity {
    case .repost: entry.subject = .init(post: post, isRepost: true)
    case .reaction(let content, let picture):
      entry.subject = .init(post: post, isRepost: false)
      // A picture under two names is two; an emoji is itself with or without the mark that asks for its picture.
      entry.sign = picture.map { "\(content) \($0)" } ?? ReactionEmoji(content)?.id ?? content
    case .zap, nil: break
    }
    return entry
  }

  fileprivate var withoutCard: HomePost {
    var post = self
    post.card = nil
    return post
  }
}

/// Mentions puts what people did with one post in one row, and everybody outside this type knows only the rows: each id
/// that goes in or out is a row's name. Inside, every post is kept as in any other list, so each rule reaches it, and
/// what it changed is said of its row.
extension HomeMaterializer {
  /// Where row `id` stands: its newest entry's place, which the shown row can still be behind.
  public func place(ofRow id: EventID) -> HomeOrder? { activityRows?.rows[id]?.place }

  func place(of id: EventID) -> HomeOrder { place(ofRow: id) ?? order(of: id) }

  /// Every row with its place, in the list's order.
  public var placesOfRows: [(row: EventID, place: HomeOrder)] {
    activityRows?.places.map { ($0.row, $0.order) } ?? order.map { ($0.id, $0) }
  }

  /// The list opens anew: what stands in several rows of one post is one (`HomeActivityRows.gather()`).
  public mutating func gatherRows() -> HomeUpdate {
    var update = HomeUpdate()
    guard let (emptied, grown) = activityRows?.gather() else { return update }
    update.removed = emptied
    update.resolved = judgedRows(of: [], and: grown)
    return update
  }

  /// Every entry the list read, also those a mute leaves out.
  public var entriesRead: [EventID] { Array(posts.keys) + hidden.keys }

  /// Entries that count no more, though nobody deleted them: they go as deleted ones do, and may come back.
  public mutating func withdraw(_ entries: [EventID]) -> HomeUpdate {
    var update = HomeUpdate()
    for id in entries {
      hidden[id] = nil
      guard !removed.contains(id), let post = posts.removeValue(forKey: id) else { continue }
      if let index = order.firstIndex(of: post.order) { order.remove(at: index) }
      stopWaiting(post)
      update.removed.append(id)
    }
    return inRows(update)
  }

  /// The row as it is drawn now; `nil` once nobody is in it.
  func drawn(_ row: HomeActivityRows.Row) -> HomePost? {
    guard let newest = row.people.places.first, var post = posts[newest.id] else { return nil }
    guard row.subject != nil else { return post }
    post.crowd = HomeActivityCrowd(
      place: row.place,
      people: row.people.places.prefix(HomeActivityCrowd.shownPeople).compactMap { posts[$0.id]?.withoutCard },
      count: row.people.count,
      signs: signs(of: row),
      isSeveral: row.people.count > 1, arrived: row.arrived)
    post.id = row.name
    return post
  }

  /// As many as the row draws. That somebody reposted the post is among them whatever else they reacted with.
  private func signs(of row: HomeActivityRows.Row) -> [HomePost] {
    var shown = Array(row.signs.places.prefix(HomeActivityCrowd.shownSigns))
    if let repost = row.signs.places.dropFirst(shown.count).first(where: { posts[$0.id]?.activity == .repost }) {
      shown[shown.count - 1] = repost
    }
    return shown.compactMap { posts[$0.id]?.withoutCard }
  }

  /// `update`, which tells of posts, as the rows have it: who joined one or went from one that others are in changes
  /// it, and it goes with the last.
  mutating func inRows(_ update: HomeUpdate) -> HomeUpdate {
    guard activityRows != nil else { return update }
    var update = update
    let gone = takeOut(update.removed)
    let new = update.top + update.late + update.appended
    let added = activityRows?.add(new.compactMap { posts[$0]?.activityEntry }) ?? .init()
    let made = Set(added.made.values)
    shareCards(added.joined.filter { !made.contains($0.row) }, new: Set(new))
    update.top = update.top.compactMap { added.made[$0] }
    update.late = update.late.compactMap { added.made[$0] }
    update.appended = update.appended.compactMap { added.made[$0] }
    update.removed = gone.emptied.filter { activityRows?.rows[$0]?.entries.isEmpty == true }
    update.muted = wholeRows(among: update.muted).whole
    update.resolved = rows(of: update.resolved, and: gone.others + added.joined.map(\.row)).filter {
      !made.contains($0)
    }
    return update
  }

  /// Who joins a row takes its card as it is: revealed by a tap, or dimmed since its post was muted.
  private mutating func shareCards(_ joined: [(entry: EventID, row: EventID)], new: Set<EventID>) {
    for (entry, row) in joined {
      let other = activityRows?.rows[row]?.entries.first { !new.contains($0.order.id) }
      if let card = other.flatMap({ posts[$0.order.id]?.card }) { posts[entry]?.card = card }
    }
  }

  /// The rows of `posts`, and `others`, each once, in the list's order; not those nobody is in.
  func rows(of posts: [EventID], and others: [EventID] = []) -> [EventID] {
    guard let activityRows else { return posts }
    return Set(posts.compactMap { activityRows.row(of: $0) } + others)
      .filter { activityRows.rows[$0]?.entries.isEmpty == false }.sorted { place(of: $0) < place(of: $1) }
  }

  /// `posts` leave their rows: the rows that are empty now, which stand until the list took them away, and those with
  /// others in them.
  mutating func takeOut(_ posts: [EventID]) -> (emptied: [EventID], others: [EventID]) {
    var (rows, seen): ([EventID], Set<EventID>) = ([], [])
    for id in posts {
      _ = hide(id)
      if let row = activityRows?.remove(id), seen.insert(row).inserted { rows.append(row) }
    }
    let isEmpty = Dictionary(uniqueKeysWithValues: rows.map { ($0, activityRows?.rows[$0]?.entries.isEmpty == true) })
    return (rows.filter { isEmpty[$0] == true }, rows.filter { isEmpty[$0] == false })
  }

  /// Of posts that a mute leaves out: the rows that go with them, and the posts in rows that stay.
  func wholeRows(among posts: [EventID]) -> (whole: [EventID], parts: [EventID]) {
    var (whole, parts): ([EventID], [EventID]) = ([], [])
    var goes: [EventID: Bool] = [:]
    for id in posts {
      guard let row = activityRows?.row(of: id) else { continue }
      let isNew = goes[row] == nil
      let leaves = goes[row] ?? leaves(row)
      goes[row] = leaves
      if !leaves { parts.append(id) } else if isNew { whole.append(row) }
    }
    return (whole, parts)
  }

  /// The rows of posts that were judged anew, and `others`: who is muted is not drawn in them any more.
  mutating func judgedRows(of posts: [EventID], and others: [EventID]) -> [EventID] {
    let changed = rows(of: posts, and: others)
    for row in changed {
      let muted = activityRows?.rows[row]?.entries.map(\.order.id).filter { self.posts[$0]?.mute == .dimmed } ?? []
      activityRows?.silence(Set(muted), in: row)
    }
    return changed
  }

  /// The list took row `id` away, or never had it. Not one that somebody is in again.
  mutating func rowWent(_ id: EventID) {
    guard let row = activityRows?.rows[id], leaves(id) else { return }
    _ = takeOut(row.entries.map(\.order.id))
    activityRows?.drop(id)
    // The first row stands where its newest entry stood, also when that one went before it.
    if row.place == newestAccepted { newestAccepted = activityRows?.newestPlace ?? oldestAccepted }
  }
}
