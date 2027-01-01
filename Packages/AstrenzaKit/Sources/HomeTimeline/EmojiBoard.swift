import NostrKit

/// Emoji as a list to choose from has them: sections, each with a heading and rows of so many beside each other. Every
/// row is as high as the others, so the number of one is its place, also of one that was never drawn.
public struct EmojiBoard: Sendable {
  public struct Section: Sendable, Identifiable {
    public let id: String
    /// Nil: no heading.
    public let title: String?
    public let emoji: [ReactionEmoji]

    public init(id: String, title: String?, emoji: [ReactionEmoji]) {
      (self.id, self.title, self.emoji) = (id, title, emoji)
    }
  }

  /// The same after something came in before the row.
  public struct RowID: Hashable, Sendable {
    public let section: Section.ID
    /// Of its first emoji in the section; nil: the heading.
    public let place: Int?
  }

  public enum Content: Sendable {
    case title(String)
    case emoji([ReactionEmoji])
  }

  public struct Row: Sendable, Identifiable {
    public let id: RowID
    public let content: Content
  }

  public let rows: [Row]
  public let columns: Int
  /// The sections that have a row, and the number of their first.
  private let starts: [(section: Section, row: Int)]

  public init(sections: [Section] = [], columns: Int = 1) {
    var (rows, starts): ([Row], [(Section, Int)]) = ([], [])
    for section in sections where !section.emoji.isEmpty {
      starts.append((section, rows.count))
      if let title = section.title {
        rows.append(Row(id: RowID(section: section.id, place: nil), content: .title(title)))
      }
      for start in stride(from: 0, to: section.emoji.count, by: columns) {
        let emoji = Array(section.emoji[start..<min(start + columns, section.emoji.count)])
        rows.append(Row(id: RowID(section: section.id, place: start), content: .emoji(emoji)))
      }
    }
    (self.rows, self.starts, self.columns) = (rows, starts, columns)
  }

  /// Those that have a row.
  public var sections: [Section] { starts.map(\.section) }

  public func firstRow(of section: Section.ID) -> Int? { starts.first { $0.section.id == section }?.row }

  /// The one a row belongs to: the first above all rows, the last below them.
  public func section(atRow row: Int) -> Section.ID? { (starts.last { $0.row <= row } ?? starts.first)?.section.id }

  public func row(withID id: RowID) -> Int? {
    guard let (section, first) = starts.first(where: { $0.section.id == id.section }) else { return nil }
    guard let place = id.place else { return section.title == nil ? nil : first }
    guard place < section.emoji.count else { return nil }
    return first + (section.title == nil ? 0 : 1) + place / columns
  }
}
