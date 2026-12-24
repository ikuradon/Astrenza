import NostrKit

/// The custom emoji an account keeps for itself (NIP-51): those its emoji list names, and the sets the list points to.
public struct EmojiLists: Hashable, Sendable {
  /// The account's emoji list, and a set of emoji by anybody.
  public static let listKind = 10_030
  public static let setKind = 30_030
  /// What is read at most: a set is by anybody.
  static let maximumSets = 50
  static let maximumEmoji = 1_000
  static let maximumTitle = 60

  /// The emoji of the list itself, or of one set.
  public struct Section: Hashable, Sendable, Identifiable {
    /// The set's address; empty for the list itself.
    public let id: String
    /// What the set is called; `nil` for the list itself and for a set without a name.
    public let title: String?
    public let emoji: [ReactionEmoji]
  }

  /// In the list's order, its own first. A picture that is in several shows in the first of them.
  public let sections: [Section]

  /// The sets `list` names, each once.
  public static func sets(in list: Event?) -> [EventCoordinate] {
    var seen: Set<EventCoordinate> = []
    let named = (list?.tags ?? []).filter { $0.name == "a" }.compactMap { $0.value.flatMap(EventCoordinate.init) }
    return Array(named.filter { $0.kind == setKind && seen.insert($0).inserted }.prefix(maximumSets))
  }

  /// `sets`: events of the sets `list` names, in any order; others do not count.
  public init(list: Event?, sets: [Event], loadable: (String) -> Bool = { _ in true }) {
    var seen: Set<ReactionEmoji> = []
    func emoji(of event: Event, in address: EventCoordinate?) -> [ReactionEmoji] {
      event.customEmoji.compactMap { custom in
        guard seen.count < Self.maximumEmoji, loadable(custom.imageURL) else { return nil }
        var custom = custom
        custom.setAddress = address ?? custom.setAddress
        let emoji = ReactionEmoji(custom)
        return seen.insert(emoji).inserted ? emoji : nil
      }
    }
    var byAddress: [EventCoordinate: Event] = [:]
    for event in sets where event.kind == Self.setKind {
      let address = EventCoordinate(kind: event.kind, pubkey: event.pubkey, identifier: Self.identifier(of: event))
      if let known = byAddress[address], (event.createdAt, known.id) < (known.createdAt, event.id) { continue }
      byAddress[address] = event
    }
    var sections = list.map { [Section(id: "", title: nil, emoji: emoji(of: $0, in: nil))] } ?? []
    for address in Self.sets(in: list) {
      guard let set = byAddress[address] else { continue }
      sections.append(Section(id: "\(address)", title: Self.title(of: set), emoji: emoji(of: set, in: address)))
    }
    self.sections = sections.filter { !$0.emoji.isEmpty }
  }

  private static func identifier(of set: Event) -> String { set.tags.first { $0.name == "d" }?.value ?? "" }

  /// On one line, and short: it is by anybody.
  private static func title(of set: Event) -> String? {
    let title = ["title", "name"].lazy.compactMap { name in set.tags.first { $0.name == name }?.value }.first
    let words = (title ?? identifier(of: set)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return words.isEmpty ? nil : String(words.prefix(maximumTitle))
  }
}
