import Foundation
import NostrKit

/// The custom emoji an account keeps for itself (NIP-51): those its emoji list names, and the sets the list points to.
public struct EmojiLists: Hashable, Sendable {
  /// The account's emoji list, and a set of emoji by anybody.
  public static let listKind = 10_030
  public static let setKind = 30_030
  /// What is read at most: a set is by anybody, and a search goes through all of them at every letter.
  static let maximumSets = 200
  static let maximumInSet = 1_000
  static let maximumEmoji = 10_000
  static let maximumTitle = 60

  /// The emoji of the list itself, or of one set.
  public struct Section: Hashable, Sendable, Identifiable {
    /// The set's address; empty for the list itself.
    public let id: String
    /// What the set is called; `nil` for the list itself and for a set without a name.
    public let title: String?
    public let emoji: [ReactionEmoji]
  }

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
  private struct Named: Hashable {
    let name: String
    let emoji: ReactionEmoji
  }

  private let named: [Named]

  /// The sets `list` names, each once.
  public static func sets(in list: Event?) -> [EventCoordinate] {
    var seen: Set<EventCoordinate> = []
    let named = (list?.tags ?? []).filter { $0.name == "a" }.compactMap { $0.value.flatMap(EventCoordinate.init) }
    return Array(named.filter { $0.kind == setKind && seen.insert($0).inserted }.prefix(maximumSets))
  }

  /// Where a list names this set.
  public static func address(of set: Event) -> EventCoordinate {
    EventCoordinate(
      kind: set.kind, pubkey: set.pubkey, identifier: set.tags.first { $0.name == "d" }?.value ?? "")
  }

  /// `sets`: events of the sets `list` names, in any order; others do not count.
  public init(list: Event?, sets: [Event], loadable: (String) -> Bool = { _ in true }) {
    var room = Self.maximumEmoji
    func emoji(of event: Event, in address: EventCoordinate?) -> [ReactionEmoji] {
      let most = min(room, address == nil ? room : Self.maximumInSet)
      var seen: Set<ReactionEmoji> = []
      var found: [ReactionEmoji] = []
      for var custom in event.customEmoji where found.count < most && loadable(custom.imageURL) {
        custom.setAddress = address ?? custom.setAddress
        let emoji = ReactionEmoji(custom)
        if seen.insert(emoji).inserted { found.append(emoji) }
      }
      room -= found.count
      return found
    }
    var byAddress: [EventCoordinate: Event] = [:]
    for event in sets where event.kind == Self.setKind {
      let address = Self.address(of: event)
      if let known = byAddress[address], (event.createdAt, known.id) < (known.createdAt, event.id) { continue }
      byAddress[address] = event
    }
    var sections = list.map { [Section(id: "", title: nil, emoji: emoji(of: $0, in: nil))] } ?? []
    for address in Self.sets(in: list) {
      guard let set = byAddress[address] else { continue }
      sections.append(Section(id: "\(address)", title: Self.title(of: set), emoji: emoji(of: set, in: address)))
    }
    self.sections = sections.filter { !$0.emoji.isEmpty }
    emojiCount = Self.maximumEmoji - room
    setCount = self.sections.count { !$0.id.isEmpty }
    listedAt = list?.createdAt
    var seen: Set<Named> = []
    named = self.sections.flatMap(\.emoji).compactMap { emoji in
      guard let name = emoji.custom?.shortcode.lowercased() else { return nil }
      let named = Named(name: name, emoji: emoji)
      return seen.insert(named).inserted ? named : nil
    }
  }

  /// The emoji with `text` in their name, the capitals aside: those of just that name first, or among many thousands
  /// nobody would get to them, then those that begin with it.
  public func matching(_ text: String, most: Int) -> [ReactionEmoji] {
    let text = text.lowercased()
    // A name has no other signs (NIP-30): what is typed in Japanese is in none of them.
    guard !text.isEmpty, text.utf8.allSatisfy({ $0 < 0x80 }) else { return [] }
    var same: [ReactionEmoji] = []
    var beginning: [ReactionEmoji] = []
    var others: [ReactionEmoji] = []
    for named in named {
      guard let place = named.name.range(of: text, options: .literal) else { continue }
      if place.lowerBound > named.name.startIndex {
        if others.count < most { others.append(named.emoji) }
      } else if place.upperBound < named.name.endIndex {
        beginning.append(named.emoji)
      } else {
        same.append(named.emoji)
      }
    }
    return Array((same + beginning + others).prefix(most))
  }

  /// On one line, and short: it is by anybody.
  private static func title(of set: Event) -> String? {
    let title = ["title", "name"].lazy.compactMap { name in set.tags.first { $0.name == name }?.value }.first
    let words = (title ?? address(of: set).identifier).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return words.isEmpty ? nil : String(words.prefix(maximumTitle))
  }
}
