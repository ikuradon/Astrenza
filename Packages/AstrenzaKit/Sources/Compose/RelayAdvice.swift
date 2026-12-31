import NostrKit
import RelayCore
import SyncCore

/// A suggestion for the account's own relay list (docs/spec.md, "Profile and relays"), from what this device knows of
/// relays without asking anybody (`RelayRecord`).
///
/// Two things it could say and does not. "Brings little new" would be wrong: new is what came first, so a slow relay looks
/// useless. And "many people you follow write there" is no reason to read a relay, unless only the own ones are read: the
/// app reads people where they write anyway.
public struct RelayAdvice: Hashable, Sendable, Identifiable {
  public enum Use: String, Hashable, Sendable {
    case reading
    case writing
    case both
  }

  public enum Reason: Hashable, Sendable {
    /// On the last so many days on which it was tried the relay did not answer, while others did.
    case silent(RelayURL, days: Int)
    /// It refused the last posts, so many in a row, the last with these words.
    case refuses(RelayURL, posts: Int, words: String)
    /// There is one relay only for this use. `people`: how many of the followed write to the offered one.
    case alone(Use, offered: RelayURL, people: Int)
    /// "My relays only": so many followed people write there and to none of the relays read.
    case unread(RelayURL, people: Int)
    /// More than NIP-65 advises.
    case many(Use, count: Int)
  }

  public let reason: Reason
  /// The list as its button leaves it.
  public let changed: [RelayListEntry]
  /// What putting it away is remembered by. Not the relay it offers: another one would be offered the next day.
  public let id: String

  /// Lines at once.
  public static let limit = 3
  /// How long one that was put away stays away, in seconds.
  public static let rest: Int64 = 90 * 86_400
  static let silentDays = 7
  static let refusedPosts = 3
  static let missedPeople = 3
  /// NIP-65: two to four relays of each kind.
  public static let enough = 4

  /// What to say of the list, the most important first. `resting`: the ids of those that were put away.
  public static func lines(
    for list: [RelayListEntry], knowing record: RelayRecord, resting: Set<String> = []
  ) -> [RelayAdvice] {
    let own = List(entries: list, record: record)
    let unread = own.unread()
    let reads = own.count(\.read)
    // The relay whose people are missed is a second one to read from, too.
    let alone = unread != nil && reads == 1 && own.count(\.write) != 1 ? nil : own.alone()
    let lines =
      own.silent() + own.refusing() + [unread, alone, own.many(.writing), own.many(.reading)].compactMap(\.self)
    return Array(lines.filter { !resting.contains($0.id) }.prefix(limit))
  }
}

/// The list the advice is about, with what is known of its relays.
private struct List {
  let entries: [RelayListEntry]
  let record: RelayRecord

  private func relay(_ entry: RelayListEntry) -> RelayURL? {
    OwnRelays.isUsable(entry) ? RouteDiscovery.usableRelay(entry.url) : nil
  }

  func count(_ use: KeyPath<RelayListEntry, Bool>) -> Int { entries.count { relay($0) != nil && $0[keyPath: use] } }

  private func silentDays(_ entry: RelayListEntry) -> Int {
    relay(entry).flatMap { record.silent[$0] } ?? 0
  }

  private func refusals(_ entry: RelayListEntry) -> RelayRecord.Refusals? {
    guard entry.write, let refusals = relay(entry).flatMap({ record.refusals[$0] }),
      refusals.posts >= RelayAdvice.refusedPosts
    else { return nil }
    return refusals
  }

  /// Such a list could not be saved, though the one now could: the only relay for a use goes once there is a second one,
  /// which `alone()` offers.
  private func blocksSaving(_ changed: [RelayListEntry]) -> Bool {
    OwnRelays.problem(with: changed).map { $0 != OwnRelays.problem(with: entries) } ?? false
  }

  func silent() -> [RelayAdvice] {
    entries.compactMap { entry -> (days: Int, advice: RelayAdvice)? in
      let (days, left) = (silentDays(entry), entries.filter { $0 != entry })
      guard let relay = relay(entry), days >= RelayAdvice.silentDays, !blocksSaving(left) else { return nil }
      return (days, RelayAdvice(reason: .silent(relay, days: days), changed: left, id: "silent \(relay.string)"))
    }
    .sorted { $0.days > $1.days }.map(\.advice)
  }

  func refusing() -> [RelayAdvice] {
    entries.compactMap { entry -> (posts: Int, advice: RelayAdvice)? in
      let left = without(\.write, in: [entry])
      guard let relay = relay(entry), let refusals = refusals(entry), silentDays(entry) < RelayAdvice.silentDays,
        !blocksSaving(left)
      else { return nil }
      return (
        refusals.posts,
        RelayAdvice(
          reason: .refuses(relay, posts: refusals.posts, words: refusals.words), changed: left,
          id: "refuses \(relay.string)")
      )
    }
    .sorted { $0.posts > $1.posts }.map(\.advice)
  }

  /// One relay alone is no list: when it is down, nobody finds the account's posts, or no reply reaches it.
  func alone() -> RelayAdvice? {
    let (reads, writes) = (count(\.read) == 1, count(\.write) == 1)
    guard reads || writes else { return nil }
    let use: RelayAdvice.Use = reads && writes ? .both : reads ? .reading : .writing
    // One that has the use already is no second one.
    let named = Set(
      entries.filter { use == .both || (use == .reading ? $0.read : $0.write) }.compactMap(relay))
    var people: [RelayURL: Int] = [:]
    for relay in record.writers.joined() where record.offered.contains(relay) && !named.contains(relay) {
      people[relay, default: 0] += 1
    }
    guard let (offered, count) = Self.most(people) else { return nil }
    return RelayAdvice(
      reason: .alone(use, offered: offered, people: count),
      changed: with(offered, read: use != .writing, write: use != .reading), id: "alone \(use.rawValue)")
  }

  func unread() -> RelayAdvice? {
    guard record.readsOwnRelays else { return nil }
    let read = Set(entries.filter(\.read).compactMap(relay))
    guard !read.isEmpty else { return nil }
    var people: [RelayURL: Int] = [:]
    let named = Set(entries.compactMap(relay))
    let isFull = entries.count >= OwnRelays.limit
    for relays in record.writers where read.isDisjoint(with: relays) {
      for relay in Set(relays) where record.offered.contains(relay) && (!isFull || named.contains(relay)) {
        people[relay, default: 0] += 1
      }
    }
    guard let (relay, count) = Self.most(people), count >= RelayAdvice.missedPeople else { return nil }
    return RelayAdvice(
      reason: .unread(relay, people: count), changed: with(relay, read: true, write: false), id: "unread")
  }

  /// The first ones stay: other apps send to those. One that does not answer or refuses goes before any other. With "My
  /// relays only" none is one too many to read from: whom only that one brings is read nowhere else (`unread()`).
  func many(_ use: RelayAdvice.Use) -> RelayAdvice? {
    guard use == .writing || !record.readsOwnRelays else { return nil }
    let path: KeyPath<RelayListEntry, Bool> = use == .reading ? \.read : \.write
    let named = entries.filter { relay($0) != nil && $0[keyPath: path] }
    guard named.count > RelayAdvice.enough else { return nil }
    func isDoubtful(_ entry: RelayListEntry) -> Bool {
      // One bad day says little.
      silentDays(entry) > 1 || use == .writing && refusals(entry) != nil
    }
    let kept = (named.filter { !isDoubtful($0) } + named.filter(isDoubtful)).prefix(RelayAdvice.enough)
    return RelayAdvice(
      reason: .many(use, count: named.count), changed: without(path, in: named.filter { !kept.contains($0) }),
      id: "many \(use.rawValue)")
  }

  private static func most(_ people: [RelayURL: Int]) -> (RelayURL, Int)? {
    people.min { ($1.value, $0.key) < ($0.value, $1.key) }.map { ($0.key, $0.value) }
  }

  // MARK: The list changed

  /// These lose the use, and one without any leaves the list.
  private func without(_ use: KeyPath<RelayListEntry, Bool>, in changed: [RelayListEntry]) -> [RelayListEntry] {
    entries.compactMap { entry in
      guard changed.contains(entry) else { return entry }
      let left = RelayListEntry(
        url: entry.url, read: entry.read && use != \.read, write: entry.write && use != \.write)
      return left.read || left.write ? left : nil
    }
  }

  /// The relay gets the use beside the one it may have.
  private func with(_ relay: RelayURL, read: Bool, write: Bool) -> [RelayListEntry] {
    guard let index = entries.firstIndex(where: { self.relay($0) == relay }) else {
      return entries + [RelayListEntry(url: relay.string, read: read, write: write)]
    }
    var changed = entries
    let known = entries[index]
    changed[index] = RelayListEntry(url: known.url, read: known.read || read, write: known.write || write)
    return changed
  }
}
