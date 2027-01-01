import HomeTimeline
import NostrKit
import Testing

/// The rows of the list to choose an emoji from: what the index jumps to, and what stays when a set comes.
struct EmojiBoardTests {
  private static func section(_ id: String, _ count: Int, title: String? = "") -> EmojiBoard.Section {
    let emoji = (0..<count).compactMap {
      CustomEmoji(tag: ["emoji", "\(id)\($0)", "https://example.com/\(id)/\($0).png"]).map(ReactionEmoji.init)
    }
    return EmojiBoard.Section(id: id, title: title.map { _ in id }, emoji: emoji)
  }

  @Test func unevenSectionsBecomeRows() {
    let board = EmojiBoard(sections: [Self.section("a", 7), Self.section("b", 0), Self.section("c", 3)], columns: 3)
    let rows = board.rows.map { row in
      switch row.content {
      case .title(let title): title
      case .emoji(let emoji): emoji.map { "\($0.content.dropFirst().dropLast())" }.joined(separator: " ")
      }
    }
    #expect(rows == ["a", "a0 a1 a2", "a3 a4 a5", "a6", "c", "c0 c1 c2"])
    #expect(Set(board.rows.map(\.id)).count == 6 && board.sections.map(\.id) == ["a", "c"])
    // What a search found has no heading.
    #expect(EmojiBoard(sections: [Self.section("found", 4, title: nil)], columns: 3).rows.count == 2)
  }

  @Test func aSectionStandsWhereItsFirstRowIs() {
    let sections = [1, 20, 6, 7].enumerated().map { Self.section("s\($0)", $1) }
    let board = EmojiBoard(sections: sections, columns: 6)
    for section in sections {
      let first = board.firstRow(of: section.id) ?? -1
      #expect(board.section(atRow: first) == section.id)
      #expect(first == 0 || board.section(atRow: first - 1) != section.id)
      #expect(board.rows[first].id.place == nil)
    }
    // Pulled beyond its ends.
    #expect(board.section(atRow: -1) == "s0" && board.section(atRow: 1_000) == "s3")
    #expect(board.firstRow(of: "gone") == nil && EmojiBoard().section(atRow: 0) == nil)
  }

  @Test func aRowIsFoundAgainAfterASetCameInBeforeIt() {
    let (own, kinds) = (Self.section("own", 5), [Self.section("smileys", 17), Self.section("found", 9, title: nil)])
    let before = EmojiBoard(sections: [own] + kinds, columns: 4)
    let after = EmojiBoard(sections: [own, Self.section("set", 10)] + kinds, columns: 4)
    for (number, row) in before.rows.enumerated() {
      let now = after.row(withID: row.id)
      #expect(now == number + (row.id.section == "own" ? 0 : 4))
      #expect(now.map { after.rows[$0].id } == row.id)
    }
    // Its set got smaller, or is gone.
    let less = EmojiBoard(sections: [Self.section("own", 4)], columns: 4)
    #expect(before.rows[2...3].map { less.row(withID: $0.id) } == [nil, nil])
  }
}
