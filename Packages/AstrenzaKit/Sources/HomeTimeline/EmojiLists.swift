import Foundation
import NostrKit

/// The custom emoji an account keeps for itself (NIP-51): those its emoji list names, and the sets the list points to.
public struct EmojiLists: Hashable, Sendable {
  /// The account's emoji list, and a set of emoji by anybody.
  public static let listKind = EmojiList.kind
  public static let setKind = EmojiList.setKind
  /// What is read at most: a set is by anybody, and a search goes through all of them at every letter.
  public static let maximumSets = 200
  static let maximumInSet = 1_000
  public static let maximumEmoji = 10_000

  /// The emoji of the list itself, or of one set.
  public struct Section: Hashable, Sendable, Identifiable {
    /// The set's address; empty for the list itself.
    public let id: String
    /// What the set is called; `nil` for the list itself and for a set without a name.
    public let title: String?
    public let emoji: [ReactionEmoji]
  }

  /// A set the list names, for a page of them all.
  public struct Named: Hashable, Sendable, Identifiable {
    public let address: EventCoordinate
    /// What this device has of it; nil: nothing, or its maker deleted it.
    public let kept: Kept?
    /// One that stands after `maximumSets` others is not even looked for.
    public let isRead: Bool
    public var id: EventCoordinate { address }
  }

  /// As much of a set as its row shows.
  public struct Kept: Hashable, Sendable {
    public let title: String?
    public let first: [ReactionEmoji]
    public let count: Int
    /// How many of them can be chosen: all, unless the sets before it have `maximumEmoji` together already.
    public let offered: Int
  }

  /// Every set the list names, in its order, also one that shows no emoji.
  public let named: [Named]
  /// Other apps keep emoji in the list that only the account's key can read.
  public let hasPrivatePart: Bool

  /// In the list's order, its own first. A picture that is in several shows in each of them: a set whose pictures others
  /// have too would be missing without a word.
  public let sections: [Section]
  /// How many the sections show together, and how many of those are sets.
  public let emojiCount: Int
  public let setCount: Int
  /// When the account's emoji list was written; nil without one. Another app that shows other emoji may have another
  /// version of it.
  public let listedAt: Int64?

  /// An emoji by its name in small letters, as a search looks for it.
  private struct Searched: Hashable {
    let name: String
    let emoji: ReactionEmoji
  }

  private let searched: [Searched]

  /// The sets `list` names that are read, each once.
  public static func sets(in list: Event?) -> [EventCoordinate] { Array(everySet(in: list).prefix(maximumSets)) }

  private static func everySet(in list: Event?) -> [EventCoordinate] {
    var seen: Set<EventCoordinate> = []
    return (list?.tags ?? []).compactMap(EmojiList.set).filter { seen.insert($0).inserted }
  }

  /// Where a list names this set.
  public static func address(of set: Event) -> EventCoordinate {
    EventCoordinate(
      kind: set.kind, pubkey: set.pubkey, identifier: set.tags.first { $0.name == "d" }?.value ?? "")
  }

  /// `sets`: events of the sets `list` names, in any order; others do not count.
  public init(list: Event?, sets: [Event], loadable: (String) -> Bool = { _ in true }) {
    var room = Self.maximumEmoji
    var byAddress: [EventCoordinate: Event] = [:]
    for event in sets where event.kind == Self.setKind {
      let address = Self.address(of: event)
      if let known = byAddress[address], (event.createdAt, known.id) < (known.createdAt, event.id) { continue }
      byAddress[address] = event
    }
    let own = EmojiSet.emoji(of: list, in: nil, most: room, loadable: loadable)
    room -= own.count
    var sections = [Section(id: "", title: nil, emoji: own)]
    var named: [Named] = []
    for (place, address) in Self.everySet(in: list).enumerated() {
      let isRead = place < Self.maximumSets
      guard isRead, let set = byAddress[address].map({ EmojiSet($0, loadable: loadable) }) else {
        named.append(Named(address: address, kept: nil, isRead: isRead))
        continue
      }
      let offered = set.emoji.prefix(room)
      room -= offered.count
      sections.append(Section(id: "\(address)", title: set.title, emoji: Array(offered)))
      let kept = Kept(
        title: set.title, first: Array(set.emoji.prefix(Self.firstOfSet)), count: set.emoji.count,
        offered: offered.count)
      named.append(Named(address: address, kept: kept, isRead: true))
    }
    self.named = named
    self.sections = sections.filter { !$0.emoji.isEmpty }
    emojiCount = Self.maximumEmoji - room
    setCount = self.sections.count { !$0.id.isEmpty }
    listedAt = list?.createdAt
    hasPrivatePart = list?.content.isEmpty == false
    var seen: Set<Searched> = []
    searched = self.sections.flatMap(\.emoji).compactMap { emoji in
      guard let name = emoji.custom?.shortcode.lowercased() else { return nil }
      let searched = Searched(name: name, emoji: emoji)
      return seen.insert(searched).inserted ? searched : nil
    }
  }

  /// Pictures in a set's row.
  private static let firstOfSet = 8

  /// The emoji with `text` in their name, the capitals aside: those of just that name first, or among many thousands
  /// nobody would get to them, then those that begin with it.
  public func matching(_ text: String, most: Int) -> [ReactionEmoji] {
    let text = text.lowercased()
    // A name has no other signs (NIP-30): what is typed in Japanese is in none of them.
    guard !text.isEmpty, text.utf8.allSatisfy({ $0 < 0x80 }) else { return [] }
    var same: [ReactionEmoji] = []
    var beginning: [ReactionEmoji] = []
    var others: [ReactionEmoji] = []
    for searched in searched {
      guard let place = searched.name.range(of: text, options: .literal) else { continue }
      if place.lowerBound > searched.name.startIndex {
        if others.count < most { others.append(searched.emoji) }
      } else if place.upperBound < searched.name.endIndex {
        beginning.append(searched.emoji)
      } else {
        same.append(searched.emoji)
      }
    }
    return Array((same + beginning + others).prefix(most))
  }
}
